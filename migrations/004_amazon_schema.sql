-- =============================================================================
-- 004_amazon_schema.sql
-- Amazon seller accounts, listings, orders, FBA inventory,
-- financial settlements, and per-line fee tracking.
-- Supports multiple seller accounts across multiple marketplaces.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- AMAZON ACCOUNTS  (one row per seller_id + marketplace combination)
-- ---------------------------------------------------------------------------
CREATE TABLE amazon.accounts (
    id                  UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    account_name        VARCHAR(200) NOT NULL,
    seller_id           VARCHAR(100) NOT NULL UNIQUE,   -- Amazon MerchantID
    marketplace_id      VARCHAR(20)  NOT NULL,          -- e.g. ATVPDKIKX0DER (US)
    marketplace_region  VARCHAR(10)  NOT NULL DEFAULT 'US',
    currency            CHAR(3)      NOT NULL DEFAULT 'USD',
    is_active           BOOLEAN      NOT NULL DEFAULT TRUE,
    created_at          TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at          TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);

-- ---------------------------------------------------------------------------
-- AMAZON LISTINGS  (per account: ASIN + seller SKU + fulfillment channel)
-- ---------------------------------------------------------------------------
CREATE TABLE amazon.listings (
    id                  UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    account_id          UUID        NOT NULL REFERENCES amazon.accounts(id) ON DELETE RESTRICT,
    product_id          UUID        REFERENCES core.products(id) ON DELETE SET NULL,
    sku                 VARCHAR(200) NOT NULL,
    asin                VARCHAR(20)  NOT NULL,
    fnsku               VARCHAR(20),
    title               VARCHAR(500),
    condition           VARCHAR(20)  NOT NULL DEFAULT 'New',
    fulfillment_channel VARCHAR(10)  NOT NULL DEFAULT 'MFN'
                            CHECK (fulfillment_channel IN ('MFN', 'FBA')),
    status              VARCHAR(20)  NOT NULL DEFAULT 'active'
                            CHECK (status IN ('active', 'inactive', 'suppressed', 'deleted')),
    price               NUMERIC(12,4),
    qty_available       INT,
    last_synced_at      TIMESTAMPTZ,
    created_at          TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at          TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    UNIQUE (account_id, sku)
);
CREATE INDEX idx_amz_listings_account ON amazon.listings(account_id);
CREATE INDEX idx_amz_listings_asin    ON amazon.listings(asin);
CREATE INDEX idx_amz_listings_sku     ON amazon.listings(sku);
CREATE INDEX idx_amz_listings_product ON amazon.listings(product_id) WHERE product_id IS NOT NULL;
CREATE INDEX idx_amz_listings_status  ON amazon.listings(account_id, status);

-- ---------------------------------------------------------------------------
-- AMAZON ORDERS
-- Links 1:1 to core.orders. Holds all Amazon-specific fields.
-- ---------------------------------------------------------------------------
CREATE TABLE amazon.orders (
    id                      UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    order_id                UUID        UNIQUE REFERENCES core.orders(id) ON DELETE SET NULL,
    account_id              UUID        NOT NULL REFERENCES amazon.accounts(id) ON DELETE RESTRICT,
    amazon_order_id         VARCHAR(50)  NOT NULL UNIQUE,  -- e.g. "113-1234567-1234567"
    marketplace_id          VARCHAR(20),
    order_status            VARCHAR(30),   -- Amazon's own status string
    fulfillment_channel     VARCHAR(10)    CHECK (fulfillment_channel IN ('AFN', 'MFN')),
    sales_channel           VARCHAR(100),
    ship_service_level      VARCHAR(50),
    order_total             NUMERIC(12,4),
    currency                CHAR(3),
    is_business_order       BOOLEAN      NOT NULL DEFAULT FALSE,
    is_prime                BOOLEAN      NOT NULL DEFAULT FALSE,
    is_premium_order        BOOLEAN      NOT NULL DEFAULT FALSE,
    buyer_email             VARCHAR(320),
    buyer_name              VARCHAR(200),
    purchase_date           TIMESTAMPTZ  NOT NULL,
    last_updated_date       TIMESTAMPTZ,
    payment_method          VARCHAR(50),
    created_at              TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at              TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_amz_orders_account      ON amazon.orders(account_id);
CREATE INDEX idx_amz_orders_purchase     ON amazon.orders(purchase_date DESC);
CREATE INDEX idx_amz_orders_status       ON amazon.orders(order_status);
CREATE INDEX idx_amz_orders_marketplace  ON amazon.orders(marketplace_id);

-- ---------------------------------------------------------------------------
-- AMAZON ORDER ITEMS
-- Links 1:1 to core.order_items.
-- ---------------------------------------------------------------------------
CREATE TABLE amazon.order_items (
    id                      UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    amazon_order_id         UUID        NOT NULL REFERENCES amazon.orders(id) ON DELETE CASCADE,
    order_item_id           UUID        UNIQUE REFERENCES core.order_items(id) ON DELETE SET NULL,
    amazon_order_item_id    VARCHAR(100) NOT NULL UNIQUE,   -- Amazon's OrderItemId
    asin                    VARCHAR(20),
    sku                     VARCHAR(200),
    title                   VARCHAR(500),
    condition               VARCHAR(20),
    qty_ordered             INT          NOT NULL,
    qty_shipped             INT          NOT NULL DEFAULT 0,
    item_price              NUMERIC(12,4),
    item_tax                NUMERIC(12,4),
    shipping_price          NUMERIC(12,4),
    shipping_tax            NUMERIC(12,4),
    promotion_discount      NUMERIC(12,4),
    is_gift                 BOOLEAN      NOT NULL DEFAULT FALSE,
    created_at              TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at              TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_amz_order_items_order ON amazon.order_items(amazon_order_id);
CREATE INDEX idx_amz_order_items_asin  ON amazon.order_items(asin) WHERE asin IS NOT NULL;
CREATE INDEX idx_amz_order_items_sku   ON amazon.order_items(sku) WHERE sku IS NOT NULL;

-- ---------------------------------------------------------------------------
-- AMAZON ORDER FEES  (FBA, referral, closing fees per order item)
-- ---------------------------------------------------------------------------
CREATE TABLE amazon.order_fees (
    id                      UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    amazon_order_item_id    UUID        NOT NULL REFERENCES amazon.order_items(id) ON DELETE CASCADE,
    fee_type                VARCHAR(100) NOT NULL,   -- 'ReferralFee', 'FBAFee', 'VariableClosingFee'
    amount                  NUMERIC(12,4) NOT NULL,
    currency                CHAR(3)      NOT NULL DEFAULT 'USD',
    created_at              TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_amz_fees_item ON amazon.order_fees(amazon_order_item_id);

-- ---------------------------------------------------------------------------
-- AMAZON FBA INVENTORY  (daily snapshot of FBA stock levels per fulfillment center)
-- ---------------------------------------------------------------------------
CREATE TABLE amazon.fba_inventory (
    id                  UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    account_id          UUID        NOT NULL REFERENCES amazon.accounts(id) ON DELETE RESTRICT,
    listing_id          UUID        REFERENCES amazon.listings(id) ON DELETE SET NULL,
    sku                 VARCHAR(200) NOT NULL,
    fnsku               VARCHAR(20),
    asin                VARCHAR(20),
    fulfillment_center  VARCHAR(10),
    qty_available       INT          NOT NULL DEFAULT 0,
    qty_inbound         INT          NOT NULL DEFAULT 0,
    qty_reserved        INT          NOT NULL DEFAULT 0,
    qty_unfulfillable   INT          NOT NULL DEFAULT 0,
    snapshot_date       DATE         NOT NULL DEFAULT CURRENT_DATE,
    created_at          TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    UNIQUE (account_id, sku, fulfillment_center, snapshot_date)
);
CREATE INDEX idx_fba_inventory_account ON amazon.fba_inventory(account_id);
CREATE INDEX idx_fba_inventory_sku     ON amazon.fba_inventory(sku);
CREATE INDEX idx_fba_inventory_date    ON amazon.fba_inventory(snapshot_date DESC);

-- ---------------------------------------------------------------------------
-- AMAZON SETTLEMENTS  (financial disbursement reports)
-- ---------------------------------------------------------------------------
CREATE TABLE amazon.settlements (
    id                      UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    account_id              UUID        NOT NULL REFERENCES amazon.accounts(id) ON DELETE RESTRICT,
    settlement_report_id    VARCHAR(50)  NOT NULL,
    settlement_start_date   DATE         NOT NULL,
    settlement_end_date     DATE         NOT NULL,
    deposit_date            DATE,
    total_amount            NUMERIC(14,4),
    currency                CHAR(3),
    import_status           VARCHAR(20)  NOT NULL DEFAULT 'pending'
                                CHECK (import_status IN ('pending', 'imported', 'error')),
    imported_at             TIMESTAMPTZ,
    created_at              TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    UNIQUE (account_id, settlement_report_id)
);
CREATE INDEX idx_amz_settlements_account ON amazon.settlements(account_id);
CREATE INDEX idx_amz_settlements_dates   ON amazon.settlements(settlement_start_date, settlement_end_date);
CREATE INDEX idx_amz_settlements_deposit ON amazon.settlements(deposit_date DESC);

-- ---------------------------------------------------------------------------
-- AMAZON SETTLEMENT LINE ITEMS
-- ---------------------------------------------------------------------------
CREATE TABLE amazon.settlement_items (
    id                      UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    settlement_id           UUID        NOT NULL REFERENCES amazon.settlements(id) ON DELETE CASCADE,
    amazon_order_id         VARCHAR(50),   -- May be NULL for non-order transactions
    amazon_order_item_id    VARCHAR(100),
    sku                     VARCHAR(200),
    transaction_type        VARCHAR(100),  -- 'Order', 'Refund', 'ServiceFee', 'FBAInventoryFee'
    amount_type             VARCHAR(100),  -- 'ItemPrice', 'Promotion', 'FBAFees'
    amount_description      VARCHAR(200),
    amount                  NUMERIC(14,4),
    quantity                INT,
    marketplace_name        VARCHAR(100),
    fulfillment_center      VARCHAR(10),
    posted_date             TIMESTAMPTZ,
    created_at              TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_settlement_items_settlement ON amazon.settlement_items(settlement_id);
CREATE INDEX idx_settlement_items_order      ON amazon.settlement_items(amazon_order_id)
    WHERE amazon_order_id IS NOT NULL;
CREATE INDEX idx_settlement_items_sku        ON amazon.settlement_items(sku)
    WHERE sku IS NOT NULL;
CREATE INDEX idx_settlement_items_posted     ON amazon.settlement_items(posted_date DESC);
