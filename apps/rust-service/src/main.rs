mod config;
mod db;
mod error;
mod handlers;
mod models;

use axum::{
    Router,
    routing::{get, post},
};
use metrics_exporter_prometheus::PrometheusBuilder;
use sqlx::postgres::PgPoolOptions;
use tower_http::trace::TraceLayer;
use tracing_subscriber::{layer::SubscriberExt, util::SubscriberInitExt};

use crate::config::Config;

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    tracing_subscriber::registry()
        .with(tracing_subscriber::EnvFilter::try_from_default_env().unwrap_or_else(|_| "info".into()))
        .with(tracing_subscriber::fmt::layer())
        .init();

    let config = Config::from_env();

    let pool = PgPoolOptions::new()
        .max_connections(10)
        .connect(&config.database_url)
        .await?;

    // Set search_path to rust_bench schema
    sqlx::query("SET search_path TO rust_bench")
        .execute(&pool)
        .await?;

    // Run embedded migrations
    sqlx::migrate!("./migrations").run(&pool).await?;

    // Prometheus metrics recorder
    let prometheus_handle = PrometheusBuilder::new().install_recorder()?;

    // Background task: expose process RSS and CPU so the dashboard can compare with other runtimes
    tokio::spawn(async {
        loop {
            // RSS from /proc/self/status
            if let Ok(status) = tokio::fs::read_to_string("/proc/self/status").await {
                for line in status.lines() {
                    if line.starts_with("VmRSS:") {
                        if let Some(kb_str) = line.split_whitespace().nth(1) {
                            if let Ok(kb) = kb_str.parse::<f64>() {
                                metrics::gauge!("process_resident_memory_bytes").set(kb * 1024.0);
                            }
                        }
                        break;
                    }
                }
            }

            // CPU seconds from /proc/self/stat: fields utime+stime (after last ')') / CLK_TCK
            if let Ok(stat) = tokio::fs::read_to_string("/proc/self/stat").await {
                // Find the closing ')' of the comm field to skip past it safely
                if let Some(after_comm) = stat.rfind(')') {
                    let fields: Vec<&str> = stat[after_comm + 1..].split_whitespace().collect();
                    // fields[11] = utime, fields[12] = stime (0-indexed from after comm+state)
                    if fields.len() > 12 {
                        let utime: u64 = fields[11].parse().unwrap_or(0);
                        let stime: u64 = fields[12].parse().unwrap_or(0);
                        let cpu_ticks = utime + stime;
                        // CLK_TCK is 100 on Linux; store as nanoseconds for precision then convert
                        let cpu_seconds = cpu_ticks as f64 / 100.0;
                        // Stored as a gauge so float precision is preserved; rate() still works in PromQL
                        metrics::gauge!("process_cpu_seconds_total").set(cpu_seconds);
                    }
                }
            }

            tokio::time::sleep(tokio::time::Duration::from_secs(5)).await;
        }
    });

    let app = Router::new()
        .route("/health", get(handlers::health))
        .route("/metrics", get(move || {
            let handle = prometheus_handle.clone();
            async move { handle.render() }
        }))
        .route("/api/orders", post(handlers::create_order))
        .route("/api/orders", get(handlers::list_orders))
        .route("/api/orders/:id", get(handlers::get_order))
        .route("/api/stats", get(handlers::get_stats))
        .layer(TraceLayer::new_for_http())
        .with_state(pool);

    let addr = format!("0.0.0.0:{}", config.port);
    tracing::info!("rust-bench listening on {}", addr);

    let listener = tokio::net::TcpListener::bind(&addr).await?;
    axum::serve(listener, app).await?;

    Ok(())
}
