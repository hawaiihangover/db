-- =============================================================================
-- 007_import_schema.sql
-- Staging / landing-zone tables for historical data ingestion from
-- SkuVault and Teapplix, plus an import batch log.
--
-- Design principles:
--   - All source columns stored as TEXT to avoid type-cast failures on dirty data
--   - raw_data JSONB stores the full row for any unmapped columns
--   - import_status drives idempotent ETL: 'pending' → 'processed' | 'error' | 'skipped'
--   - processed_*_id is backfilled by ETL once a canonical row is created
--   - Rows are never deleted; failures are reprocessed by resetting import_status
-- =============================================================================

-- ---------------------------------------------------------------------------
-- IMPORT BATCHES  (one row per file upload / API pull)
-- ---------------------------------------------------------------------------
CREATE TABLE import.import_batches (
    id              VARCHAR(100) NOT NULL PRIMARY KEY,  -- UUID or timestamp slug
    source_system   VARCHAR(30)  NOT NULL
                        CHECK (source_system IN ('skuvault', 'teapplix', 'amazon', 'shopify', 'manual')),
    data_type       VARCHAR(50)  NOT NULL,   -- 'products', 'inventory', 'transactions', 'orders', 'shipments'
    filename        TEXT,
    total_rows      INT,
    rows_processed  INT          NOT NULL DEFAULT 0,
    rows_errored    INT          NOT NULL DEFAULT 0,
    rows_skipped    INT          NOT NULL DEFAULT 0,
    status          VARCHAR(20)  NOT NULL DEFAULT 'in_progress'
                        CHECK (status IN ('in_progress', 'completed', 'failed', 'partial')),
    notes           TEXT,
    imported_by     VARCHAR(200),
    started_at      TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    completed_at    TIMESTAMPTZ
);
CREATE INDEX idx_import_batches_source ON import.import_batches(source_system, data_type);
CREATE INDEX idx_import_batches_status ON import.import_batches(status);

-- ---------------------------------------------------------------------------
-- SKUVAULT STAGING — Products
-- Source: SkuVault product export (CSV or API)
-- ---------------------------------------------------------------------------
CREATE TABLE import.sv_products (
    id                      BIGSERIAL    PRIMARY KEY,
    batch_id                VARCHAR(100) NOT NULL REFERENCES import.import_batches(id),
    sku                     TEXT,
    description             TEXT,
    classification          TEXT,
    cost                    TEXT,
    retail_price            TEXT,
    supplier_name           TEXT,
    supplier_sku            TEXT,
    weight                  TEXT,
    barcode                 TEXT,
    qty_on_hand             TEXT,
    brand                   TEXT,
    category                TEXT,
    raw_data                JSONB,       -- Full row; unmapped columns land here
    import_status           VARCHAR(20)  NOT NULL DEFAULT 'pending'
                                CHECK (import_status IN ('pending', 'processed', 'error', 'skipped')),
    error_message           TEXT,
    mapped_product_id       UUID         REFERENCES core.products(id) ON DELETE SET NULL,
    imported_at             TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    processed_at            TIMESTAMPTZ
);
CREATE INDEX idx_sv_products_batch   ON import.sv_products(batch_id);
CREATE INDEX idx_sv_products_sku     ON import.sv_products(sku);
CREATE INDEX idx_sv_products_status  ON import.sv_products(import_status)
    WHERE import_status = 'pending';

-- ---------------------------------------------------------------------------
-- SKUVAULT STAGING — Inventory Snapshots
-- Source: SkuVault inventory quantity export (CSV or GetInventoryByLocation API)
-- ---------------------------------------------------------------------------
CREATE TABLE import.sv_inventory_snapshots (
    id                      BIGSERIAL    PRIMARY KEY,
    batch_id                VARCHAR(100) NOT NULL REFERENCES import.import_batches(id),
    snapshot_date           TEXT,
    warehouse_name          TEXT,
    location_code           TEXT,
    sku                     TEXT,
    qty_on_hand             TEXT,
    qty_available           TEXT,
    qty_allocated           TEXT,
    raw_data                JSONB,
    import_status           VARCHAR(20)  NOT NULL DEFAULT 'pending'
                                CHECK (import_status IN ('pending', 'processed', 'error', 'skipped')),
    error_message           TEXT,
    imported_at             TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    processed_at            TIMESTAMPTZ
);
CREATE INDEX idx_sv_inv_batch   ON import.sv_inventory_snapshots(batch_id);
CREATE INDEX idx_sv_inv_sku     ON import.sv_inventory_snapshots(sku);
CREATE INDEX idx_sv_inv_status  ON import.sv_inventory_snapshots(import_status)
    WHERE import_status = 'pending';

-- ---------------------------------------------------------------------------
-- SKUVAULT STAGING — Transaction History
-- Source: SkuVault GetTransactions API or transaction export
-- ---------------------------------------------------------------------------
CREATE TABLE import.sv_transactions (
    id                      BIGSERIAL    PRIMARY KEY,
    batch_id                VARCHAR(100) NOT NULL REFERENCES import.import_batches(id),
    transaction_date        TEXT,
    transaction_type        TEXT,
    sku                     TEXT,
    warehouse_name          TEXT,
    location_code           TEXT,
    quantity                TEXT,
    reference_number        TEXT,
    notes                   TEXT,
    raw_data                JSONB,
    import_status           VARCHAR(20)  NOT NULL DEFAULT 'pending'
                                CHECK (import_status IN ('pending', 'processed', 'error', 'skipped')),
    error_message           TEXT,
    mapped_txn_id           UUID         REFERENCES inventory.transactions(id) ON DELETE SET NULL,
    imported_at             TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    processed_at            TIMESTAMPTZ
);
CREATE INDEX idx_sv_txn_batch   ON import.sv_transactions(batch_id);
CREATE INDEX idx_sv_txn_sku     ON import.sv_transactions(sku);
CREATE INDEX idx_sv_txn_status  ON import.sv_transactions(import_status)
    WHERE import_status = 'pending';

-- ---------------------------------------------------------------------------
-- TEAPPLIX STAGING — Orders / Sales
-- Source: Teapplix order export (CSV)
-- ---------------------------------------------------------------------------
CREATE TABLE import.tpx_orders (
    id                      BIGSERIAL    PRIMARY KEY,
    batch_id                VARCHAR(100) NOT NULL REFERENCES import.import_batches(id),
    teapplix_id             TEXT,
    channel_order_id        TEXT,
    channel                 TEXT,
    store_name              TEXT,
    order_date              TEXT,
    order_status            TEXT,
    buyer_name              TEXT,
    buyer_email             TEXT,
    ship_name               TEXT,
    ship_address1           TEXT,
    ship_address2           TEXT,
    ship_city               TEXT,
    ship_state              TEXT,
    ship_zip                TEXT,
    ship_country            TEXT,
    sku                     TEXT,
    item_title              TEXT,
    quantity                TEXT,
    unit_price              TEXT,
    item_total              TEXT,
    order_total             TEXT,
    shipping_amount         TEXT,
    tax_amount              TEXT,
    raw_data                JSONB,
    import_status           VARCHAR(20)  NOT NULL DEFAULT 'pending'
                                CHECK (import_status IN ('pending', 'processed', 'error', 'skipped')),
    error_message           TEXT,
    mapped_order_id         UUID         REFERENCES core.orders(id) ON DELETE SET NULL,
    imported_at             TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    processed_at            TIMESTAMPTZ
);
CREATE INDEX idx_tpx_orders_batch         ON import.tpx_orders(batch_id);
CREATE INDEX idx_tpx_orders_channel_order ON import.tpx_orders(channel_order_id);
CREATE INDEX idx_tpx_orders_teapplix_id   ON import.tpx_orders(teapplix_id);
CREATE INDEX idx_tpx_orders_status        ON import.tpx_orders(import_status)
    WHERE import_status = 'pending';

-- ---------------------------------------------------------------------------
-- TEAPPLIX STAGING — Shipments
-- Source: Teapplix shipment export (CSV)
-- ---------------------------------------------------------------------------
CREATE TABLE import.tpx_shipments (
    id                      BIGSERIAL    PRIMARY KEY,
    batch_id                VARCHAR(100) NOT NULL REFERENCES import.import_batches(id),
    teapplix_id             TEXT,
    channel_order_id        TEXT,
    channel                 TEXT,
    store_name              TEXT,
    ship_date               TEXT,
    carrier                 TEXT,
    service                 TEXT,
    tracking_number         TEXT,
    postage                 TEXT,
    weight                  TEXT,
    ship_name               TEXT,
    ship_address1           TEXT,
    ship_address2           TEXT,
    ship_city               TEXT,
    ship_state              TEXT,
    ship_zip                TEXT,
    ship_country            TEXT,
    sku_list                TEXT,       -- May contain multiple SKUs (CSV within CSV)
    quantity_list           TEXT,
    raw_data                JSONB,
    import_status           VARCHAR(20)  NOT NULL DEFAULT 'pending'
                                CHECK (import_status IN ('pending', 'processed', 'error', 'skipped')),
    error_message           TEXT,
    mapped_shipment_id      UUID         REFERENCES shipping.shipments(id) ON DELETE SET NULL,
    imported_at             TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    processed_at            TIMESTAMPTZ
);
CREATE INDEX idx_tpx_shipments_batch         ON import.tpx_shipments(batch_id);
CREATE INDEX idx_tpx_shipments_channel_order ON import.tpx_shipments(channel_order_id);
CREATE INDEX idx_tpx_shipments_teapplix_id   ON import.tpx_shipments(teapplix_id);
CREATE INDEX idx_tpx_shipments_tracking      ON import.tpx_shipments(tracking_number);
CREATE INDEX idx_tpx_shipments_status        ON import.tpx_shipments(import_status)
    WHERE import_status = 'pending';
