-- =============================================================================
-- 002_core_schema.sql
-- Core business entities: brands, categories, products, kits, customers,
-- addresses, orders, order lines, purchase orders, and returns.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- BRANDS
-- ---------------------------------------------------------------------------
CREATE TABLE core.brands (
    id          UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    name        VARCHAR(200) NOT NULL,
    code        VARCHAR(50)  UNIQUE,
    is_active   BOOLEAN      NOT NULL DEFAULT TRUE,
    created_at  TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at  TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);

-- ---------------------------------------------------------------------------
-- CATEGORIES  (self-referential hierarchy via ltree path)
-- ---------------------------------------------------------------------------
CREATE TABLE core.categories (
    id          UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    parent_id   UUID        REFERENCES core.categories(id) ON DELETE SET NULL,
    name        VARCHAR(200) NOT NULL,
    slug        VARCHAR(200) NOT NULL UNIQUE,
    path        LTREE,       -- e.g. 'Electronics.Cables.USB'
    sort_order  SMALLINT     NOT NULL DEFAULT 0,
    is_active   BOOLEAN      NOT NULL DEFAULT TRUE,
    created_at  TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at  TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_categories_path   ON core.categories USING GIST(path);
CREATE INDEX idx_categories_parent ON core.categories(parent_id) WHERE parent_id IS NOT NULL;

-- ---------------------------------------------------------------------------
-- VENDORS
-- ---------------------------------------------------------------------------
CREATE TABLE core.vendors (
    id              UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    name            VARCHAR(300) NOT NULL,
    code            VARCHAR(50)  UNIQUE,
    contact_name    VARCHAR(200),
    email           VARCHAR(320),
    phone           VARCHAR(50),
    website         VARCHAR(500),
    address         TEXT,
    payment_terms   VARCHAR(100),   -- e.g. 'Net 30'
    lead_time_days  SMALLINT,
    notes           TEXT,
    is_active       BOOLEAN      NOT NULL DEFAULT TRUE,
    created_at      TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at      TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);

-- ---------------------------------------------------------------------------
-- PRODUCTS
-- ---------------------------------------------------------------------------
CREATE TABLE core.products (
    id                  UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    sku                 VARCHAR(100) NOT NULL UNIQUE,
    -- Self-referential for parent/variant relationships
    parent_product_id   UUID        REFERENCES core.products(id) ON DELETE SET NULL,
    product_type        VARCHAR(20)  NOT NULL DEFAULT 'simple'
                            CHECK (product_type IN ('simple', 'variant', 'kit', 'bundle')),
    name                VARCHAR(500) NOT NULL,
    description         TEXT,
    short_description   TEXT,
    brand_id            UUID        REFERENCES core.brands(id) ON DELETE SET NULL,
    category_id         UUID        REFERENCES core.categories(id) ON DELETE SET NULL,
    vendor_id           UUID        REFERENCES core.vendors(id) ON DELETE SET NULL,
    vendor_sku          VARCHAR(100),
    upc                 VARCHAR(50),
    ean                 VARCHAR(50),
    asin                VARCHAR(20),    -- Cached primary ASIN for quick lookup
    cost                NUMERIC(12,4),  -- Default landed cost (COGS)
    msrp                NUMERIC(12,4),
    weight_oz           NUMERIC(10,4),
    length_in           NUMERIC(10,4),
    width_in            NUMERIC(10,4),
    height_in           NUMERIC(10,4),
    hs_tariff_code      VARCHAR(20),
    country_of_origin   CHAR(2),
    is_taxable          BOOLEAN      NOT NULL DEFAULT TRUE,
    is_active           BOOLEAN      NOT NULL DEFAULT TRUE,
    notes               TEXT,
    created_at          TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at          TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);
CREATE UNIQUE INDEX idx_products_sku         ON core.products(sku);
CREATE INDEX        idx_products_upc         ON core.products(upc) WHERE upc IS NOT NULL;
CREATE INDEX        idx_products_asin        ON core.products(asin) WHERE asin IS NOT NULL;
CREATE INDEX        idx_products_parent      ON core.products(parent_product_id) WHERE parent_product_id IS NOT NULL;
CREATE INDEX        idx_products_brand       ON core.products(brand_id) WHERE brand_id IS NOT NULL;
CREATE INDEX        idx_products_category    ON core.products(category_id) WHERE category_id IS NOT NULL;
CREATE INDEX        idx_products_active      ON core.products(is_active);
CREATE INDEX        idx_products_type        ON core.products(product_type);
-- Trigram index for fuzzy name/SKU search
CREATE INDEX        idx_products_name_trgm   ON core.products USING GIN (name gin_trgm_ops);
CREATE INDEX        idx_products_sku_trgm    ON core.products USING GIN (sku gin_trgm_ops);

-- ---------------------------------------------------------------------------
-- PRODUCT ATTRIBUTES  (EAV for flexible, channel-specific attributes)
-- ---------------------------------------------------------------------------
CREATE TABLE core.product_attributes (
    id              UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    product_id      UUID        NOT NULL REFERENCES core.products(id) ON DELETE CASCADE,
    attribute_name  VARCHAR(100) NOT NULL,
    attribute_value TEXT,
    created_at      TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at      TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    UNIQUE (product_id, attribute_name)
);
CREATE INDEX idx_product_attributes_product ON core.product_attributes(product_id);

-- ---------------------------------------------------------------------------
-- PRODUCT IMAGES
-- ---------------------------------------------------------------------------
CREATE TABLE core.product_images (
    id          UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    product_id  UUID        NOT NULL REFERENCES core.products(id) ON DELETE CASCADE,
    url         TEXT        NOT NULL,
    alt_text    VARCHAR(500),
    sort_order  SMALLINT     NOT NULL DEFAULT 0,
    is_primary  BOOLEAN      NOT NULL DEFAULT FALSE,
    created_at  TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_product_images_product ON core.product_images(product_id);

-- ---------------------------------------------------------------------------
-- KITS / BUNDLES
-- A kit is a product (product_type = 'kit') composed of one or more
-- simple component products. Inventory is tracked at the component level.
-- ---------------------------------------------------------------------------
CREATE TABLE core.kits (
    id                      UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    kit_product_id          UUID        NOT NULL REFERENCES core.products(id) ON DELETE CASCADE,
    component_product_id    UUID        NOT NULL REFERENCES core.products(id) ON DELETE RESTRICT,
    quantity                NUMERIC(10,4) NOT NULL DEFAULT 1 CHECK (quantity > 0),
    sort_order              SMALLINT     NOT NULL DEFAULT 0,
    notes                   TEXT,
    is_active               BOOLEAN      NOT NULL DEFAULT TRUE,
    created_at              TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at              TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    UNIQUE (kit_product_id, component_product_id),
    -- A kit cannot reference itself as a component
    CONSTRAINT kits_no_self_reference CHECK (kit_product_id <> component_product_id)
);
CREATE INDEX idx_kits_kit_product       ON core.kits(kit_product_id);
CREATE INDEX idx_kits_component_product ON core.kits(component_product_id);

-- ---------------------------------------------------------------------------
-- CUSTOMERS
-- ---------------------------------------------------------------------------
CREATE TABLE core.customers (
    id                      UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    email                   VARCHAR(320),
    first_name              VARCHAR(200),
    last_name               VARCHAR(200),
    phone                   VARCHAR(50),
    -- Channel source references (populated on first match)
    shopify_customer_id     BIGINT      UNIQUE,
    amazon_buyer_email      VARCHAR(320),   -- Obfuscated by Amazon; store for reference
    is_active               BOOLEAN      NOT NULL DEFAULT TRUE,
    created_at              TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at              TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_customers_email          ON core.customers(email) WHERE email IS NOT NULL;
CREATE INDEX idx_customers_shopify        ON core.customers(shopify_customer_id) WHERE shopify_customer_id IS NOT NULL;

-- ---------------------------------------------------------------------------
-- CUSTOMER ADDRESSES
-- ---------------------------------------------------------------------------
CREATE TABLE core.customer_addresses (
    id              UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    customer_id     UUID        NOT NULL REFERENCES core.customers(id) ON DELETE CASCADE,
    address_type    VARCHAR(20)  NOT NULL DEFAULT 'shipping'
                        CHECK (address_type IN ('shipping', 'billing', 'both')),
    first_name      VARCHAR(200),
    last_name       VARCHAR(200),
    company         VARCHAR(200),
    address1        VARCHAR(500) NOT NULL,
    address2        VARCHAR(500),
    city            VARCHAR(200) NOT NULL,
    state           VARCHAR(200),
    zip             VARCHAR(20),
    country         CHAR(2)      NOT NULL DEFAULT 'US',
    phone           VARCHAR(50),
    is_default      BOOLEAN      NOT NULL DEFAULT FALSE,
    created_at      TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at      TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_customer_addresses_customer ON core.customer_addresses(customer_id);

-- ---------------------------------------------------------------------------
-- ORDERS  (canonical, channel-agnostic)
-- Shipping address is snapshot-denormalized for legal immutability.
-- Channel-specific details live in amazon.orders / shopify.orders.
-- ---------------------------------------------------------------------------
CREATE TABLE core.orders (
    id                  UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    order_number        VARCHAR(100) NOT NULL UNIQUE,   -- Internal reference
    channel             VARCHAR(20)  NOT NULL
                            CHECK (channel IN ('amazon', 'shopify', 'manual', 'other')),
    channel_order_id    VARCHAR(200),   -- Amazon order-id or Shopify order-id
    channel_order_name  VARCHAR(200),   -- e.g. Shopify "#1001"
    customer_id         UUID        REFERENCES core.customers(id) ON DELETE SET NULL,
    status              VARCHAR(50)  NOT NULL DEFAULT 'pending'
                            CHECK (status IN (
                                'pending', 'confirmed', 'processing', 'shipped',
                                'partially_shipped', 'delivered', 'cancelled',
                                'returned', 'refunded'
                            )),
    ordered_at          TIMESTAMPTZ  NOT NULL,
    ship_by_date        TIMESTAMPTZ,
    shipped_date        TIMESTAMPTZ,
    currency            CHAR(3)      NOT NULL DEFAULT 'USD',
    subtotal            NUMERIC(12,4) NOT NULL DEFAULT 0,
    discount_amount     NUMERIC(12,4) NOT NULL DEFAULT 0,
    shipping_amount     NUMERIC(12,4) NOT NULL DEFAULT 0,
    tax_amount          NUMERIC(12,4) NOT NULL DEFAULT 0,
    total_amount        NUMERIC(12,4) NOT NULL DEFAULT 0,
    -- Shipping address snapshot
    ship_name           VARCHAR(400),
    ship_company        VARCHAR(200),
    ship_address1       VARCHAR(500),
    ship_address2       VARCHAR(500),
    ship_city           VARCHAR(200),
    ship_state          VARCHAR(200),
    ship_zip            VARCHAR(20),
    ship_country        CHAR(2),
    ship_phone          VARCHAR(50),
    -- Misc
    notes               TEXT,
    internal_notes      TEXT,
    is_gift             BOOLEAN      NOT NULL DEFAULT FALSE,
    gift_message        TEXT,
    created_at          TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at          TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);
CREATE UNIQUE INDEX idx_orders_order_number      ON core.orders(order_number);
CREATE UNIQUE INDEX idx_orders_channel_order_id  ON core.orders(channel, channel_order_id)
    WHERE channel_order_id IS NOT NULL;
CREATE INDEX        idx_orders_customer          ON core.orders(customer_id) WHERE customer_id IS NOT NULL;
CREATE INDEX        idx_orders_status            ON core.orders(status);
CREATE INDEX        idx_orders_ordered_at        ON core.orders(ordered_at DESC);
CREATE INDEX        idx_orders_channel_date      ON core.orders(channel, ordered_at DESC);

-- ---------------------------------------------------------------------------
-- ORDER STATUS HISTORY
-- ---------------------------------------------------------------------------
CREATE TABLE core.order_status_history (
    id          UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    order_id    UUID        NOT NULL REFERENCES core.orders(id) ON DELETE CASCADE,
    status      VARCHAR(50)  NOT NULL,
    notes       TEXT,
    changed_by  VARCHAR(200),
    created_at  TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_order_status_history_order ON core.order_status_history(order_id);

-- ---------------------------------------------------------------------------
-- ORDER ITEMS
-- SKU/name are snapshot-denormalized; product_id may be NULL if the product
-- was not yet mapped at import time.
-- ---------------------------------------------------------------------------
CREATE TABLE core.order_items (
    id              UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    order_id        UUID        NOT NULL REFERENCES core.orders(id) ON DELETE CASCADE,
    product_id      UUID        REFERENCES core.products(id) ON DELETE SET NULL,
    sku             VARCHAR(100) NOT NULL,
    name            VARCHAR(500),
    quantity        INT          NOT NULL CHECK (quantity > 0),
    unit_price      NUMERIC(12,4) NOT NULL,
    discount        NUMERIC(12,4) NOT NULL DEFAULT 0,
    tax             NUMERIC(12,4) NOT NULL DEFAULT 0,
    total           NUMERIC(12,4) NOT NULL,
    channel_item_id VARCHAR(200),    -- Amazon OrderItemId or Shopify line item id
    is_kit          BOOLEAN      NOT NULL DEFAULT FALSE,
    refunded_qty    INT          NOT NULL DEFAULT 0,
    created_at      TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at      TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_order_items_order   ON core.order_items(order_id);
CREATE INDEX idx_order_items_product ON core.order_items(product_id) WHERE product_id IS NOT NULL;
CREATE INDEX idx_order_items_sku     ON core.order_items(sku);

-- ---------------------------------------------------------------------------
-- PURCHASE ORDERS
-- warehouse_id FK is deferred; added after inventory.warehouses is created.
-- ---------------------------------------------------------------------------
CREATE TABLE core.purchase_orders (
    id              UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    po_number       VARCHAR(100) NOT NULL UNIQUE,
    vendor_id       UUID        NOT NULL REFERENCES core.vendors(id) ON DELETE RESTRICT,
    warehouse_id    UUID,       -- FK added in 003_inventory_schema.sql
    status          VARCHAR(30)  NOT NULL DEFAULT 'draft'
                        CHECK (status IN ('draft', 'sent', 'confirmed', 'partial', 'received', 'cancelled')),
    order_date      DATE         NOT NULL DEFAULT CURRENT_DATE,
    expected_date   DATE,
    received_date   DATE,
    currency        CHAR(3)      NOT NULL DEFAULT 'USD',
    subtotal        NUMERIC(12,4) NOT NULL DEFAULT 0,
    shipping_cost   NUMERIC(12,4) NOT NULL DEFAULT 0,
    tax_amount      NUMERIC(12,4) NOT NULL DEFAULT 0,
    total_amount    NUMERIC(12,4) NOT NULL DEFAULT 0,
    notes           TEXT,
    created_at      TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at      TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_po_vendor ON core.purchase_orders(vendor_id);
CREATE INDEX idx_po_status ON core.purchase_orders(status);

CREATE TABLE core.purchase_order_items (
    id              UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    po_id           UUID        NOT NULL REFERENCES core.purchase_orders(id) ON DELETE CASCADE,
    product_id      UUID        NOT NULL REFERENCES core.products(id) ON DELETE RESTRICT,
    sku             VARCHAR(100) NOT NULL,
    qty_ordered     INT          NOT NULL CHECK (qty_ordered > 0),
    qty_received    INT          NOT NULL DEFAULT 0,
    unit_cost       NUMERIC(12,4) NOT NULL,
    total_cost      NUMERIC(12,4) NOT NULL,
    notes           TEXT,
    created_at      TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at      TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_po_items_po      ON core.purchase_order_items(po_id);
CREATE INDEX idx_po_items_product ON core.purchase_order_items(product_id);

-- ---------------------------------------------------------------------------
-- RETURNS / RMAs
-- ---------------------------------------------------------------------------
CREATE TABLE core.returns (
    id              UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    rma_number      VARCHAR(100) NOT NULL UNIQUE,
    order_id        UUID        REFERENCES core.orders(id) ON DELETE SET NULL,
    customer_id     UUID        REFERENCES core.customers(id) ON DELETE SET NULL,
    reason          VARCHAR(200),
    status          VARCHAR(30)  NOT NULL DEFAULT 'requested'
                        CHECK (status IN ('requested', 'approved', 'received', 'restocked', 'refunded', 'rejected')),
    refund_amount   NUMERIC(12,4),
    received_date   DATE,
    notes           TEXT,
    created_at      TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at      TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_returns_order    ON core.returns(order_id) WHERE order_id IS NOT NULL;
CREATE INDEX idx_returns_customer ON core.returns(customer_id) WHERE customer_id IS NOT NULL;

CREATE TABLE core.return_items (
    id              UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    return_id       UUID        NOT NULL REFERENCES core.returns(id) ON DELETE CASCADE,
    order_item_id   UUID        REFERENCES core.order_items(id) ON DELETE SET NULL,
    product_id      UUID        REFERENCES core.products(id) ON DELETE SET NULL,
    sku             VARCHAR(100) NOT NULL,
    qty_returned    INT          NOT NULL CHECK (qty_returned > 0),
    qty_restocked   INT          NOT NULL DEFAULT 0,
    condition       VARCHAR(50)  CHECK (condition IN ('new', 'like_new', 'damaged', 'unsellable')),
    disposition     VARCHAR(50)  CHECK (disposition IN ('restock', 'discard', 'vendor_return', 'quarantine')),
    created_at      TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_return_items_return ON core.return_items(return_id);
