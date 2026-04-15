-- =============================================================================
-- 005_shopify_schema.sql
-- Shopify stores, products, variants, customers, orders, order lines,
-- refunds, and payout/transaction tables for financial reconciliation.
-- Supports multiple stores.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- SHOPIFY STORES
-- ---------------------------------------------------------------------------
CREATE TABLE shopify.stores (
    id                  UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    store_name          VARCHAR(200) NOT NULL,
    myshopify_domain    VARCHAR(300) NOT NULL UNIQUE,  -- e.g. mystore.myshopify.com
    primary_domain      VARCHAR(300),                  -- Custom domain
    currency            CHAR(3)      NOT NULL DEFAULT 'USD',
    timezone            VARCHAR(50),
    is_active           BOOLEAN      NOT NULL DEFAULT TRUE,
    created_at          TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at          TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);

-- ---------------------------------------------------------------------------
-- SHOPIFY PRODUCTS  (product-level; variants are a separate table)
-- ---------------------------------------------------------------------------
CREATE TABLE shopify.products (
    id                  UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    store_id            UUID        NOT NULL REFERENCES shopify.stores(id) ON DELETE RESTRICT,
    product_id          UUID        REFERENCES core.products(id) ON DELETE SET NULL,
    shopify_product_id  BIGINT       NOT NULL,
    title               VARCHAR(500) NOT NULL,
    vendor              VARCHAR(200),
    product_type        VARCHAR(200),
    handle              VARCHAR(500),
    status              VARCHAR(20)  NOT NULL DEFAULT 'active'
                            CHECK (status IN ('active', 'archived', 'draft')),
    published_at        TIMESTAMPTZ,
    tags                TEXT,
    body_html           TEXT,
    last_synced_at      TIMESTAMPTZ,
    created_at          TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at          TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    UNIQUE (store_id, shopify_product_id)
);
CREATE INDEX idx_shp_products_store   ON shopify.products(store_id);
CREATE INDEX idx_shp_products_product ON shopify.products(product_id) WHERE product_id IS NOT NULL;
CREATE INDEX idx_shp_products_handle  ON shopify.products(store_id, handle) WHERE handle IS NOT NULL;

-- ---------------------------------------------------------------------------
-- SHOPIFY PRODUCT VARIANTS  (each variant maps to a core.products SKU)
-- ---------------------------------------------------------------------------
CREATE TABLE shopify.product_variants (
    id                  UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    shopify_product_id  BIGINT       NOT NULL,
    store_id            UUID        NOT NULL REFERENCES shopify.stores(id) ON DELETE RESTRICT,
    product_id          UUID        REFERENCES core.products(id) ON DELETE SET NULL,
    shopify_variant_id  BIGINT       NOT NULL,
    sku                 VARCHAR(200),
    title               VARCHAR(200),
    price               NUMERIC(12,4),
    compare_at_price    NUMERIC(12,4),
    barcode             VARCHAR(200),
    inventory_item_id   BIGINT,        -- Shopify inventory item ID for sync
    inventory_quantity  INT,
    weight              NUMERIC(10,4),
    weight_unit         VARCHAR(5),
    option1             VARCHAR(200),
    option2             VARCHAR(200),
    option3             VARCHAR(200),
    requires_shipping   BOOLEAN      NOT NULL DEFAULT TRUE,
    taxable             BOOLEAN      NOT NULL DEFAULT TRUE,
    last_synced_at      TIMESTAMPTZ,
    created_at          TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at          TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    UNIQUE (store_id, shopify_variant_id)
);
CREATE INDEX idx_shp_variants_store   ON shopify.product_variants(store_id);
CREATE INDEX idx_shp_variants_product ON shopify.product_variants(shopify_product_id);
CREATE INDEX idx_shp_variants_sku     ON shopify.product_variants(sku) WHERE sku IS NOT NULL;
CREATE INDEX idx_shp_variants_core    ON shopify.product_variants(product_id) WHERE product_id IS NOT NULL;

-- ---------------------------------------------------------------------------
-- SHOPIFY CUSTOMERS
-- ---------------------------------------------------------------------------
CREATE TABLE shopify.customers (
    id                  UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    store_id            UUID        NOT NULL REFERENCES shopify.stores(id) ON DELETE RESTRICT,
    customer_id         UUID        REFERENCES core.customers(id) ON DELETE SET NULL,
    shopify_customer_id BIGINT       NOT NULL,
    email               VARCHAR(320),
    first_name          VARCHAR(200),
    last_name           VARCHAR(200),
    phone               VARCHAR(50),
    orders_count        INT          NOT NULL DEFAULT 0,
    total_spent         NUMERIC(14,4) NOT NULL DEFAULT 0,
    accepts_marketing   BOOLEAN      NOT NULL DEFAULT FALSE,
    verified_email      BOOLEAN      NOT NULL DEFAULT TRUE,
    tags                TEXT,
    note                TEXT,
    last_synced_at      TIMESTAMPTZ,
    created_at          TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at          TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    UNIQUE (store_id, shopify_customer_id)
);
CREATE INDEX idx_shp_customers_store    ON shopify.customers(store_id);
CREATE INDEX idx_shp_customers_email    ON shopify.customers(email) WHERE email IS NOT NULL;
CREATE INDEX idx_shp_customers_core     ON shopify.customers(customer_id) WHERE customer_id IS NOT NULL;

-- ---------------------------------------------------------------------------
-- SHOPIFY ORDERS
-- Links 1:1 to core.orders. Holds all Shopify-specific fields.
-- ---------------------------------------------------------------------------
CREATE TABLE shopify.orders (
    id                  UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    store_id            UUID        NOT NULL REFERENCES shopify.stores(id) ON DELETE RESTRICT,
    order_id            UUID        UNIQUE REFERENCES core.orders(id) ON DELETE SET NULL,
    shopify_order_id    BIGINT       NOT NULL,
    order_number        INT,          -- Shopify's sequential number (e.g. 1001)
    name                VARCHAR(50),  -- e.g. '#1001'
    email               VARCHAR(320),
    phone               VARCHAR(50),
    financial_status    VARCHAR(30),  -- 'paid', 'pending', 'refunded', 'partially_refunded'
    fulfillment_status  VARCHAR(30),  -- 'fulfilled', 'partial', 'unfulfilled', null
    gateway             VARCHAR(100),
    is_test             BOOLEAN      NOT NULL DEFAULT FALSE,
    processed_at        TIMESTAMPTZ,
    closed_at           TIMESTAMPTZ,
    cancelled_at        TIMESTAMPTZ,
    cancel_reason       VARCHAR(100),
    subtotal            NUMERIC(12,4),
    total_discounts     NUMERIC(12,4),
    total_shipping      NUMERIC(12,4),
    total_tax           NUMERIC(12,4),
    total_price         NUMERIC(12,4),
    currency            CHAR(3),
    tags                TEXT,
    note                TEXT,
    referring_site      TEXT,
    landing_site        TEXT,
    source_name         VARCHAR(100),
    discount_codes      TEXT[],
    created_at          TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at          TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    UNIQUE (store_id, shopify_order_id)
);
CREATE INDEX idx_shp_orders_store       ON shopify.orders(store_id);
CREATE INDEX idx_shp_orders_processed   ON shopify.orders(processed_at DESC);
CREATE INDEX idx_shp_orders_financial   ON shopify.orders(financial_status);
CREATE INDEX idx_shp_orders_fulfillment ON shopify.orders(fulfillment_status);

-- ---------------------------------------------------------------------------
-- SHOPIFY ORDER LINE ITEMS
-- ---------------------------------------------------------------------------
CREATE TABLE shopify.order_items (
    id                  UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    shopify_order_id    BIGINT       NOT NULL,
    store_id            UUID        NOT NULL REFERENCES shopify.stores(id) ON DELETE RESTRICT,
    order_item_id       UUID        UNIQUE REFERENCES core.order_items(id) ON DELETE SET NULL,
    shopify_line_id     BIGINT       NOT NULL,
    shopify_variant_id  BIGINT,
    shopify_product_id  BIGINT,
    sku                 VARCHAR(200),
    title               VARCHAR(500),
    variant_title       VARCHAR(200),
    quantity            INT          NOT NULL,
    price               NUMERIC(12,4),
    total_discount      NUMERIC(12,4),
    tax_lines           JSONB,
    properties          JSONB,
    fulfillment_status  VARCHAR(30),
    requires_shipping   BOOLEAN      NOT NULL DEFAULT TRUE,
    created_at          TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    UNIQUE (store_id, shopify_line_id)
);
CREATE INDEX idx_shp_order_items_order ON shopify.order_items(shopify_order_id);
CREATE INDEX idx_shp_order_items_sku   ON shopify.order_items(sku) WHERE sku IS NOT NULL;

-- ---------------------------------------------------------------------------
-- SHOPIFY REFUNDS
-- ---------------------------------------------------------------------------
CREATE TABLE shopify.refunds (
    id                  UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    store_id            UUID        NOT NULL REFERENCES shopify.stores(id) ON DELETE RESTRICT,
    shopify_order_id    BIGINT       NOT NULL,
    return_id           UUID        REFERENCES core.returns(id) ON DELETE SET NULL,
    shopify_refund_id   BIGINT       NOT NULL,
    processed_at        TIMESTAMPTZ,
    restock             BOOLEAN      NOT NULL DEFAULT FALSE,
    note                TEXT,
    refund_line_items   JSONB,
    transactions        JSONB,
    created_at          TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    UNIQUE (store_id, shopify_refund_id)
);
CREATE INDEX idx_shp_refunds_order ON shopify.refunds(shopify_order_id);
CREATE INDEX idx_shp_refunds_store ON shopify.refunds(store_id);

-- ---------------------------------------------------------------------------
-- SHOPIFY PAYOUTS  (Shopify Payments disbursements)
-- ---------------------------------------------------------------------------
CREATE TABLE shopify.payouts (
    id              UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    store_id        UUID        NOT NULL REFERENCES shopify.stores(id) ON DELETE RESTRICT,
    shopify_payout_id BIGINT    NOT NULL,
    status          VARCHAR(20),   -- 'scheduled', 'in_transit', 'paid', 'failed', 'cancelled'
    payout_date     DATE,
    currency        CHAR(3),
    amount          NUMERIC(14,4),
    created_at      TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    UNIQUE (store_id, shopify_payout_id)
);
CREATE INDEX idx_shp_payouts_store ON shopify.payouts(store_id);
CREATE INDEX idx_shp_payouts_date  ON shopify.payouts(payout_date DESC);

-- ---------------------------------------------------------------------------
-- SHOPIFY PAYOUT TRANSACTIONS  (individual line items within a payout)
-- ---------------------------------------------------------------------------
CREATE TABLE shopify.payout_transactions (
    id                              UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    payout_id                       UUID        NOT NULL REFERENCES shopify.payouts(id) ON DELETE CASCADE,
    shopify_transaction_id          BIGINT       NOT NULL,
    transaction_type                VARCHAR(50),
    is_test                         BOOLEAN      NOT NULL DEFAULT FALSE,
    payout_status                   VARCHAR(30),
    currency                        CHAR(3),
    amount                          NUMERIC(14,4),
    fee                             NUMERIC(14,4),
    net                             NUMERIC(14,4),
    source_type                     VARCHAR(50),
    source_id                       BIGINT,
    source_order_transaction_id     BIGINT,
    processed_at                    TIMESTAMPTZ,
    created_at                      TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_shp_payout_txns_payout ON shopify.payout_transactions(payout_id);
