-- =============================================================================
-- 003_inventory_schema.sql
-- Warehouse management, bin-level location tracking, stock levels,
-- immutable inventory transaction ledger, and SkuVault integration tables.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- WAREHOUSES
-- ---------------------------------------------------------------------------
CREATE TABLE inventory.warehouses (
    id          UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    code        VARCHAR(20)  NOT NULL UNIQUE,
    name        VARCHAR(200) NOT NULL,
    address     TEXT,
    phone       VARCHAR(50),
    email       VARCHAR(320),
    is_3pl      BOOLEAN      NOT NULL DEFAULT FALSE,
    is_default  BOOLEAN      NOT NULL DEFAULT FALSE,
    is_active   BOOLEAN      NOT NULL DEFAULT TRUE,
    created_at  TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at  TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);

-- Add deferred FK on core.purchase_orders now that warehouses exists
ALTER TABLE core.purchase_orders
    ADD CONSTRAINT fk_po_warehouse
    FOREIGN KEY (warehouse_id)
    REFERENCES inventory.warehouses(id)
    ON DELETE SET NULL;

-- ---------------------------------------------------------------------------
-- WAREHOUSE LOCATIONS  (zone / aisle / bay / shelf / bin)
-- ---------------------------------------------------------------------------
CREATE TABLE inventory.warehouse_locations (
    id              UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    warehouse_id    UUID        NOT NULL REFERENCES inventory.warehouses(id) ON DELETE CASCADE,
    location_code   VARCHAR(100) NOT NULL,   -- e.g. 'A-01-03-B'
    description     VARCHAR(200),
    zone            VARCHAR(50),
    aisle           VARCHAR(20),
    bay             VARCHAR(20),
    level           VARCHAR(20),
    bin             VARCHAR(20),
    location_type   VARCHAR(30)  NOT NULL DEFAULT 'pick'
                        CHECK (location_type IN
                            ('pick', 'bulk', 'receiving', 'staging', 'returns', 'quarantine')),
    is_pickable     BOOLEAN      NOT NULL DEFAULT TRUE,
    is_active       BOOLEAN      NOT NULL DEFAULT TRUE,
    created_at      TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at      TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    UNIQUE (warehouse_id, location_code)
);
CREATE INDEX idx_wh_locations_warehouse ON inventory.warehouse_locations(warehouse_id);
CREATE INDEX idx_wh_locations_code      ON inventory.warehouse_locations(warehouse_id, location_code);
CREATE INDEX idx_wh_locations_type      ON inventory.warehouse_locations(location_type);

-- ---------------------------------------------------------------------------
-- STOCK LEVELS  (current on-hand per SKU per warehouse)
-- qty_available is a stored generated column: on_hand - reserved
-- ---------------------------------------------------------------------------
CREATE TABLE inventory.stock (
    id                  UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    warehouse_id        UUID        NOT NULL REFERENCES inventory.warehouses(id) ON DELETE RESTRICT,
    product_id          UUID        NOT NULL REFERENCES core.products(id) ON DELETE RESTRICT,
    sku                 VARCHAR(100) NOT NULL,
    qty_on_hand         INT          NOT NULL DEFAULT 0 CHECK (qty_on_hand >= 0),
    qty_reserved        INT          NOT NULL DEFAULT 0 CHECK (qty_reserved >= 0),
    qty_available       INT GENERATED ALWAYS AS (qty_on_hand - qty_reserved) STORED,
    qty_incoming        INT          NOT NULL DEFAULT 0,    -- On open POs
    reorder_point       INT,
    reorder_qty         INT,
    max_qty             INT,
    last_counted_at     TIMESTAMPTZ,
    updated_at          TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    UNIQUE (warehouse_id, sku)
);
CREATE INDEX idx_stock_warehouse ON inventory.stock(warehouse_id);
CREATE INDEX idx_stock_product   ON inventory.stock(product_id);
CREATE INDEX idx_stock_sku       ON inventory.stock(sku);

-- ---------------------------------------------------------------------------
-- STOCK LOCATION DETAIL  (bin-level breakdown of qty_on_hand)
-- ---------------------------------------------------------------------------
CREATE TABLE inventory.stock_locations (
    id              UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    location_id     UUID        NOT NULL REFERENCES inventory.warehouse_locations(id) ON DELETE RESTRICT,
    product_id      UUID        NOT NULL REFERENCES core.products(id) ON DELETE RESTRICT,
    sku             VARCHAR(100) NOT NULL,
    qty_on_hand     INT          NOT NULL DEFAULT 0 CHECK (qty_on_hand >= 0),
    lot_number      VARCHAR(100),
    expiration_date DATE,
    updated_at      TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    UNIQUE (location_id, sku, COALESCE(lot_number, ''))
);
CREATE INDEX idx_stock_locations_location ON inventory.stock_locations(location_id);
CREATE INDEX idx_stock_locations_sku      ON inventory.stock_locations(sku);
CREATE INDEX idx_stock_locations_product  ON inventory.stock_locations(product_id);

-- ---------------------------------------------------------------------------
-- INVENTORY TRANSACTIONS  (immutable ledger — never update or delete rows)
-- Every stock movement is appended here. The stock table is the materialized
-- summary. Reference_id is a text FK (not enforced) to allow cross-table refs.
-- ---------------------------------------------------------------------------
CREATE TABLE inventory.transactions (
    id              UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    warehouse_id    UUID        NOT NULL REFERENCES inventory.warehouses(id) ON DELETE RESTRICT,
    location_id     UUID        REFERENCES inventory.warehouse_locations(id) ON DELETE SET NULL,
    product_id      UUID        REFERENCES core.products(id) ON DELETE SET NULL,
    sku             VARCHAR(100) NOT NULL,
    txn_type        VARCHAR(50)  NOT NULL
                        CHECK (txn_type IN (
                            'receipt', 'sale', 'adjustment_up', 'adjustment_down',
                            'transfer_in', 'transfer_out', 'return_to_stock',
                            'damage', 'loss', 'count_correction',
                            'kit_build', 'kit_disassemble', 'initial_import'
                        )),
    quantity        INT          NOT NULL,   -- Positive = in, negative = out
    qty_before      INT,
    qty_after       INT,
    reference_type  VARCHAR(50),   -- 'order', 'po', 'return', 'adjustment', 'import'
    reference_id    VARCHAR(200),  -- UUID or external ID of the referenced record
    lot_number      VARCHAR(100),
    notes           TEXT,
    performed_by    VARCHAR(200),
    source_system   VARCHAR(30),   -- 'skuvault', 'teapplix', 'manual', 'amazon', 'shopify'
    created_at      TIMESTAMPTZ  NOT NULL DEFAULT NOW()
    -- Intentionally no updated_at — this table is append-only
);
CREATE INDEX idx_inv_txn_warehouse  ON inventory.transactions(warehouse_id);
CREATE INDEX idx_inv_txn_product    ON inventory.transactions(product_id) WHERE product_id IS NOT NULL;
CREATE INDEX idx_inv_txn_sku        ON inventory.transactions(sku);
CREATE INDEX idx_inv_txn_created    ON inventory.transactions(created_at DESC);
CREATE INDEX idx_inv_txn_type       ON inventory.transactions(txn_type);
CREATE INDEX idx_inv_txn_reference  ON inventory.transactions(reference_type, reference_id)
    WHERE reference_type IS NOT NULL;
CREATE INDEX idx_inv_txn_source     ON inventory.transactions(source_system)
    WHERE source_system IS NOT NULL;

-- ---------------------------------------------------------------------------
-- SKUVAULT INTEGRATION  (maps internal products/warehouses to SkuVault IDs)
-- ---------------------------------------------------------------------------
CREATE TABLE inventory.skuvault_products (
    id                  UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    product_id          UUID        UNIQUE REFERENCES core.products(id) ON DELETE CASCADE,
    sku                 VARCHAR(100) NOT NULL UNIQUE,
    skuvault_guid       UUID        UNIQUE,
    classification      VARCHAR(100),
    supplier_info       JSONB,
    sync_status         VARCHAR(20)  NOT NULL DEFAULT 'pending'
                            CHECK (sync_status IN ('pending', 'synced', 'error')),
    last_synced_at      TIMESTAMPTZ,
    created_at          TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at          TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_sv_products_sync ON inventory.skuvault_products(sync_status);

CREATE TABLE inventory.skuvault_warehouses (
    id                          UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    warehouse_id                UUID        UNIQUE REFERENCES inventory.warehouses(id) ON DELETE CASCADE,
    skuvault_warehouse_name     VARCHAR(200) NOT NULL UNIQUE,
    skuvault_warehouse_id       VARCHAR(100) UNIQUE,
    last_synced_at              TIMESTAMPTZ,
    created_at                  TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);
