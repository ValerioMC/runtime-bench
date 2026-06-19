pub struct Config {
    pub database_url: String,
    pub db_schema: String,
    pub port: u16,
}

impl Config {
    pub fn from_env() -> Self {
        let database_url = std::env::var("DATABASE_URL")
            .unwrap_or_else(|_| "postgres://bench:bench@localhost:5432/bench".to_string());
        let db_schema = std::env::var("DB_SCHEMA")
            .unwrap_or_else(|_| "rust_bench".to_string());
        let port: u16 = std::env::var("PORT")
            .unwrap_or_else(|_| "8084".to_string())
            .parse()
            .expect("PORT must be a valid u16");

        Self { database_url, db_schema, port }
    }
}
