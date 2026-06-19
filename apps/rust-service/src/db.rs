use rust_decimal::Decimal;
use sqlx::PgPool;
use uuid::Uuid;

use crate::error::AppError;
use crate::models::{
    CreateOrderRequest, Order, OrderItem, OrderWithItems, StatsResponse,
};
use std::collections::HashMap;

fn resolve_discount(total_items: i32) -> Decimal {
    if total_items >= 10 {
        Decimal::from(10)
    } else if total_items >= 5 {
        Decimal::from(5)
    } else {
        Decimal::ZERO
    }
}

fn welford_anomaly(amounts: &[Decimal], current: Decimal) -> (f64, Decimal) {
    if amounts.len() < 2 {
        return (0.0, Decimal::ZERO);
    }
    let mut n: u32 = 0;
    let mut mean = 0.0f64;
    let mut m2 = 0.0f64;
    for a in amounts {
        n += 1;
        let x = a.to_string().parse::<f64>().unwrap_or(0.0);
        let delta = x - mean;
        mean += delta / n as f64;
        m2 += delta * (x - mean);
    }
    let std_dev = (m2 / (n - 1) as f64).sqrt();
    if std_dev < 0.01 {
        return (0.0, Decimal::ZERO);
    }
    let current_f = current.to_string().parse::<f64>().unwrap_or(0.0);
    let z_score = (current_f - mean) / std_dev;
    let score = (z_score.abs() / 3.0).min(1.0);
    let score_decimal = Decimal::try_from(score).unwrap_or(Decimal::ZERO).round_dp(4);
    (z_score, score_decimal)
}

pub async fn create_order(
    pool: &PgPool,
    request: CreateOrderRequest,
) -> Result<OrderWithItems, AppError> {
    if request.items.is_empty() {
        return Err(AppError::Validation("items must not be empty".to_string()));
    }
    for item in &request.items {
        if item.unit_price <= Decimal::ZERO {
            return Err(AppError::Validation("unitPrice must be greater than 0".to_string()));
        }
        if item.quantity < 1 {
            return Err(AppError::Validation("quantity must be at least 1".to_string()));
        }
    }

    let total_items: i32 = request.items.iter().map(|i| i.quantity).sum();
    let discount_pct = resolve_discount(total_items);

    let gross: Decimal = request.items.iter()
        .map(|i| i.unit_price * Decimal::from(i.quantity))
        .sum();

    let multiplier = Decimal::ONE - (discount_pct / Decimal::from(100));
    let discounted_total = (gross * multiplier).round_dp(2);

    let recent_amounts: Vec<Decimal> = sqlx::query_scalar(
        "SELECT total_amount FROM rust_bench.orders ORDER BY created_at DESC LIMIT 4000"
    )
    .fetch_all(pool)
    .await?;

    let (z_score, anomaly_score) = welford_anomaly(&recent_amounts, discounted_total);

    let adjustment = if z_score > 2.0 {
        Decimal::new(102, 2)
    } else if z_score < -1.0 {
        Decimal::new(99, 2)
    } else {
        Decimal::ONE
    };
    let total_amount = (discounted_total * adjustment).round_dp(2);

    let mut tx = pool.begin().await?;

    let order = sqlx::query_as::<_, Order>(
        "INSERT INTO rust_bench.orders (customer_name, customer_email, total_amount, discount_pct, anomaly_score)
         VALUES ($1, $2, $3, $4, $5)
         RETURNING *"
    )
    .bind(&request.customer_name)
    .bind(&request.customer_email)
    .bind(total_amount)
    .bind(discount_pct)
    .bind(anomaly_score)
    .fetch_one(&mut *tx)
    .await?;

    let mut items = Vec::new();
    for item_req in &request.items {
        let subtotal = (item_req.unit_price * Decimal::from(item_req.quantity)).round_dp(2);
        let item = sqlx::query_as::<_, OrderItem>(
            "INSERT INTO rust_bench.order_items (order_id, product_name, unit_price, quantity, subtotal)
             VALUES ($1, $2, $3, $4, $5)
             RETURNING *"
        )
        .bind(order.id)
        .bind(&item_req.product_name)
        .bind(item_req.unit_price)
        .bind(item_req.quantity)
        .bind(subtotal)
        .fetch_one(&mut *tx)
        .await?;
        items.push(item);
    }

    tx.commit().await?;

    Ok(OrderWithItems {
        id: order.id,
        customer_name: order.customer_name,
        customer_email: order.customer_email,
        total_amount: order.total_amount,
        discount_pct: order.discount_pct,
        anomaly_score: order.anomaly_score,
        status: order.status,
        created_at: order.created_at,
        items,
    })
}

pub async fn list_orders(
    pool: &PgPool,
    page: i64,
    size: i64,
) -> Result<Vec<OrderWithItems>, AppError> {
    let offset = page * size;

    let orders = sqlx::query_as::<_, Order>(
        "SELECT * FROM rust_bench.orders ORDER BY created_at DESC LIMIT $1 OFFSET $2"
    )
    .bind(size)
    .bind(offset)
    .fetch_all(pool)
    .await?;

    let mut result = Vec::new();
    for order in orders {
        let items = sqlx::query_as::<_, OrderItem>(
            "SELECT * FROM rust_bench.order_items WHERE order_id = $1"
        )
        .bind(order.id)
        .fetch_all(pool)
        .await?;

        result.push(OrderWithItems {
            id: order.id,
            customer_name: order.customer_name,
            customer_email: order.customer_email,
            total_amount: order.total_amount,
            discount_pct: order.discount_pct,
            anomaly_score: order.anomaly_score,
            status: order.status,
            created_at: order.created_at,
            items,
        });
    }

    Ok(result)
}

pub async fn get_order(pool: &PgPool, id: Uuid) -> Result<OrderWithItems, AppError> {
    let order = sqlx::query_as::<_, Order>(
        "SELECT * FROM rust_bench.orders WHERE id = $1"
    )
    .bind(id)
    .fetch_optional(pool)
    .await?
    .ok_or_else(|| AppError::NotFound(format!("Order not found: {}", id)))?;

    let items = sqlx::query_as::<_, OrderItem>(
        "SELECT * FROM rust_bench.order_items WHERE order_id = $1"
    )
    .bind(order.id)
    .fetch_all(pool)
    .await?;

    Ok(OrderWithItems {
        id: order.id,
        customer_name: order.customer_name,
        customer_email: order.customer_email,
        total_amount: order.total_amount,
        discount_pct: order.discount_pct,
        anomaly_score: order.anomaly_score,
        status: order.status,
        created_at: order.created_at,
        items,
    })
}

pub async fn get_stats(pool: &PgPool) -> Result<StatsResponse, AppError> {
    let total_orders: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM rust_bench.orders")
        .fetch_one(pool)
        .await?;

    let total_revenue: Decimal = sqlx::query_scalar(
        "SELECT COALESCE(SUM(total_amount), 0) FROM rust_bench.orders"
    )
    .fetch_one(pool)
    .await?;

    let avg_order_value = if total_orders > 0 {
        (total_revenue / Decimal::from(total_orders)).round_dp(2)
    } else {
        Decimal::ZERO
    };

    let status_rows: Vec<(String, i64)> = sqlx::query_as(
        "SELECT status, COUNT(*) FROM rust_bench.orders GROUP BY status"
    )
    .fetch_all(pool)
    .await?;

    let mut orders_by_status: HashMap<String, i64> = HashMap::new();
    for (status, count) in status_rows {
        orders_by_status.insert(status, count);
    }

    Ok(StatsResponse {
        total_orders,
        total_revenue,
        avg_order_value,
        orders_by_status,
    })
}
