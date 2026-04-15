-- =============================================================================
-- 006_shipping_schema.sql
-- Carriers, carrier services, shipments, shipment line items,
-- Teapplix integration tables, and return/RMA shipping records.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- CARRIERS
-- ---------------------------------------------------------------------------
CREATE TABLE shipping.carriers (
    id                      UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    code                    VARCHAR(30)  NOT NULL UNIQUE,  -- 'UPS', 'USPS', 'FEDEX', 'DHL'
    name                    VARCHAR(200) NOT NULL,
    tracking_url_template   TEXT,  -- e.g. 'https://wwwapps.ups.com/tracking/tracking.cgi?tracknum={tracking_number}'
    is_active               BOOLEAN      NOT NULL DEFAULT TRUE,
    created_at              TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);

-- ---------------------------------------------------------------------------
-- CARRIER SERVICES  (e.g. UPS Ground, USPS Priority Mail, FedEx 2Day)
-- ---------------------------------------------------------------------------
CREATE TABLE shipping.carrier_services (
    id          UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    carrier_id  UUID        NOT NULL REFERENCES shipping.carriers(id) ON DELETE CASCADE,
    code        VARCHAR(100) NOT NULL,
    name        VARCHAR(200) NOT NULL,
    is_active   BOOLEAN      NOT NULL DEFAULT TRUE,
    created_at  TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    UNIQUE (carrier_id, code)
);
CREATE INDEX idx_carrier_services_carrier ON shipping.carrier_services(carrier_id);

-- ---------------------------------------------------------------------------
-- SHIPMENTS
-- One order can have multiple shipments (partial shipments, split packages).
-- Shipping address is snapshot-denormalized (legal immutability).
-- ---------------------------------------------------------------------------
CREATE TABLE shipping.shipments (
    id                      UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    order_id                UUID        REFERENCES core.orders(id) ON DELETE SET NULL,
    warehouse_id            UUID        REFERENCES inventory.warehouses(id) ON DELETE SET NULL,
    carrier_id              UUID        REFERENCES shipping.carriers(id) ON DELETE SET NULL,
    service_id              UUID        REFERENCES shipping.carrier_services(id) ON DELETE SET NULL,
    tracking_number         VARCHAR(200),
    teapplix_shipment_id    VARCHAR(200) UNIQUE,   -- Teapplix's own identifier
    status                  VARCHAR(30)  NOT NULL DEFAULT 'label_created'
                                CHECK (status IN (
                                    'label_created', 'picked_up', 'in_transit',
                                    'out_for_delivery', 'delivered', 'exception', 'void'
                                )),
    ship_date               DATE,
    estimated_delivery      DATE,
    delivered_date          TIMESTAMPTZ,
    weight_oz               NUMERIC(10,4),
    length_in               NUMERIC(10,4),
    width_in                NUMERIC(10,4),
    height_in               NUMERIC(10,4),
    shipping_cost           NUMERIC(12,4),  -- Actual postage cost
    shipping_charged        NUMERIC(12,4),  -- Amount charged to customer
    insurance_cost          NUMERIC(12,4),
    label_url               TEXT,
    -- Shipping address snapshot
    ship_name               VARCHAR(400),
    ship_company            VARCHAR(200),
    ship_address1           VARCHAR(500),
    ship_address2           VARCHAR(500),
    ship_city               VARCHAR(200),
    ship_state              VARCHAR(200),
    ship_zip                VARCHAR(20),
    ship_country            CHAR(2),
    notes                   TEXT,
    source_system           VARCHAR(30)  NOT NULL DEFAULT 'teapplix',
    created_at              TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at              TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_shipments_order        ON shipping.shipments(order_id) WHERE order_id IS NOT NULL;
CREATE INDEX idx_shipments_tracking     ON shipping.shipments(tracking_number) WHERE tracking_number IS NOT NULL;
CREATE INDEX idx_shipments_teapplix_id  ON shipping.shipments(teapplix_shipment_id) WHERE teapplix_shipment_id IS NOT NULL;
CREATE INDEX idx_shipments_ship_date    ON shipping.shipments(ship_date DESC);
CREATE INDEX idx_shipments_status       ON shipping.shipments(status);
CREATE INDEX idx_shipments_warehouse    ON shipping.shipments(warehouse_id) WHERE warehouse_id IS NOT NULL;

-- ---------------------------------------------------------------------------
-- SHIPMENT ITEMS  (which order items / SKUs are in each shipment)
-- ---------------------------------------------------------------------------
CREATE TABLE shipping.shipment_items (
    id              UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    shipment_id     UUID        NOT NULL REFERENCES shipping.shipments(id) ON DELETE CASCADE,
    order_item_id   UUID        REFERENCES core.order_items(id) ON DELETE SET NULL,
    sku             VARCHAR(100) NOT NULL,
    quantity        INT          NOT NULL CHECK (quantity > 0),
    created_at      TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_shipment_items_shipment ON shipping.shipment_items(shipment_id);
CREATE INDEX idx_shipment_items_order_item ON shipping.shipment_items(order_item_id)
    WHERE order_item_id IS NOT NULL;

-- ---------------------------------------------------------------------------
-- TEAPPLIX ACCOUNTS  (multiple Teapplix accounts/stores if applicable)
-- ---------------------------------------------------------------------------
CREATE TABLE shipping.teapplix_accounts (
    id              UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    account_name    VARCHAR(200) NOT NULL UNIQUE,
    account_code    VARCHAR(50)  UNIQUE,
    is_active       BOOLEAN      NOT NULL DEFAULT TRUE,
    created_at      TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);

-- ---------------------------------------------------------------------------
-- TEAPPLIX ORDERS  (Teapplix-specific metadata linked to core orders)
-- Populated during historical ingestion and ongoing sync.
-- ---------------------------------------------------------------------------
CREATE TABLE shipping.teapplix_orders (
    id                  UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    order_id            UUID        UNIQUE REFERENCES core.orders(id) ON DELETE SET NULL,
    account_id          UUID        REFERENCES shipping.teapplix_accounts(id) ON DELETE SET NULL,
    teapplix_id         VARCHAR(100) NOT NULL UNIQUE,  -- Teapplix internal order ID
    channel_order_id    VARCHAR(200),  -- Marketplace order ID as seen by Teapplix
    channel             VARCHAR(50),   -- 'amazon', 'shopify', etc.
    store_name          VARCHAR(200),
    carrier_code        VARCHAR(30),
    service_code        VARCHAR(100),
    tracking_number     VARCHAR(200),
    shipped_date        DATE,
    postage             NUMERIC(12,4),
    raw_data            JSONB,         -- Full Teapplix export row
    last_synced_at      TIMESTAMPTZ,
    created_at          TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at          TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_teapplix_orders_channel ON shipping.teapplix_orders(channel_order_id)
    WHERE channel_order_id IS NOT NULL;
CREATE INDEX idx_teapplix_orders_shipped ON shipping.teapplix_orders(shipped_date DESC);
