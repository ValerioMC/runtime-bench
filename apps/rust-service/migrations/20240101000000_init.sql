CREATE SCHEMA IF NOT EXISTS rust_bench;

CREATE TABLE rust_bench.orders (
    id             UUID         PRIMARY KEY DEFAULT gen_random_uuid(),
    customer_name  VARCHAR(255) NOT NULL,
    customer_email VARCHAR(255) NOT NULL,
    total_amount   DECIMAL(12,2) NOT NULL,
    discount_pct   DECIMAL(5,2)  NOT NULL DEFAULT 0,
    status         VARCHAR(50)   NOT NULL DEFAULT 'pending',
    created_at     TIMESTAMPTZ   NOT NULL DEFAULT NOW()
);

CREATE TABLE rust_bench.order_items (
    id           UUID         PRIMARY KEY DEFAULT gen_random_uuid(),
    order_id     UUID         NOT NULL REFERENCES rust_bench.orders(id) ON DELETE CASCADE,
    product_name VARCHAR(255) NOT NULL,
    unit_price   DECIMAL(12,2) NOT NULL,
    quantity     INTEGER       NOT NULL,
    subtotal     DECIMAL(12,2) NOT NULL
);

CREATE INDEX ON rust_bench.order_items(order_id);
