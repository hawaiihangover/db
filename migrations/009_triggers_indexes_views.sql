-- =============================================================================
-- 009_triggers_indexes_views.sql
-- Shared trigger function for updated_at, cross-schema composite indexes,
-- and reporting views.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- UPDATED_AT TRIGGER FUNCTION
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION core.set_updated_at()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
BEGIN
    NEW.updated_at = NOW();
    RETURN NEW;
END;
$$;

-- Apply trigger to every table in each schema that has an updated_at column
DO $$
DECLARE
    r RECORD;
BEGIN
    FOR r IN
        SELECT c.table_schema, c.table_name
        FROM information_schema.columns c
        JOIN information_schema.tables t
            ON t.table_schema = c.table_schema
           AND t.table_name   = c.table_name
        WHERE c.column_name  = 'updated_at'
          AND t.table_type   = 'BASE TABLE'
          AND c.table_schema IN ('core', 'inventory', 'amazon', 'shopify', 'shipping')
        ORDER BY c.table_schema, c.table_name
    LOOP
        EXECUTE format(
            'CREATE TRIGGER trg_set_updated_at
             BEFORE UPDATE ON %I.%I
             FOR EACH ROW EXECUTE FUNCTION core.set_updated_at()',
            r.table_schema, r.table_name
        );
    END LOOP;
END $$;

-- ---------------------------------------------------------------------------
-- ADDITIONAL COMPOSITE / PARTIAL INDEXES FOR HOT QUERY PATHS
-- ---------------------------------------------------------------------------

-- Orders needing fulfillment (processing queue)
CREATE INDEX idx_orders_needs_fulfillment
    ON core.orders(ordered_at)
    WHERE status IN ('confirmed', 'processing');

-- Active product lookup by brand + category
CREATE INDEX idx_products_brand_category
    ON core.products(brand_id, category_id)
    WHERE is_active = TRUE;

-- Inventory below reorder point (reorder report)
CREATE INDEX idx_stock_below_reorder
    ON inventory.stock(warehouse_id, sku)
    WHERE qty_available < COALESCE(reorder_point, 0);

-- Active Amazon listings by account + ASIN (price/qty sync)
CREATE INDEX idx_amz_listings_active
    ON amazon.listings(account_id, asin)
    WHERE status = 'active';

-- Open Shopify orders (dashboard)
CREATE INDEX idx_shp_orders_unfulfilled
    ON shopify.orders(processed_at)
    WHERE fulfillment_status = 'unfulfilled' OR fulfillment_status IS NULL;

-- Shipments in transit (tracking update queue)
CREATE INDEX idx_shipments_in_transit
    ON shipping.shipments(ship_date)
    WHERE status IN ('picked_up', 'in_transit', 'out_for_delivery');

-- ---------------------------------------------------------------------------
-- VIEWS
-- ---------------------------------------------------------------------------

-- ── Inventory summary (current stock across all warehouses) ─────────────────
CREATE OR REPLACE VIEW inventory.v_stock_summary AS
SELECT
    w.code                  AS warehouse_code,
    w.name                  AS warehouse_name,
    p.sku,
    p.name                  AS product_name,
    b.name                  AS brand,
    s.qty_on_hand,
    s.qty_reserved,
    s.qty_available,
    s.qty_incoming,
    s.reorder_point,
    CASE
        WHEN s.qty_available < COALESCE(s.reorder_point, 0) THEN TRUE
        ELSE FALSE
    END                     AS needs_reorder,
    s.last_counted_at,
    s.updated_at
FROM inventory.stock s
JOIN inventory.warehouses w ON w.id = s.warehouse_id
JOIN core.products        p ON p.id = s.product_id
LEFT JOIN core.brands     b ON b.id = p.brand_id
WHERE p.is_active = TRUE;

-- ── Order summary (orders with shipment and channel info) ───────────────────
CREATE OR REPLACE VIEW core.v_order_summary AS
SELECT
    o.id                    AS order_id,
    o.order_number,
    o.channel,
    o.channel_order_id,
    o.status,
    o.ordered_at,
    o.total_amount,
    o.currency,
    o.ship_name,
    o.ship_city,
    o.ship_state,
    o.ship_country,
    COUNT(oi.id)            AS line_count,
    SUM(oi.quantity)        AS total_units,
    s.tracking_number,
    s.ship_date,
    s.status                AS shipment_status,
    c.code                  AS carrier_code,
    cs.name                 AS carrier_service
FROM core.orders              o
LEFT JOIN core.order_items    oi ON oi.order_id   = o.id
LEFT JOIN shipping.shipments  s  ON s.order_id    = o.id
LEFT JOIN shipping.carriers   c  ON c.id          = s.carrier_id
LEFT JOIN shipping.carrier_services cs ON cs.id   = s.service_id
GROUP BY o.id, s.tracking_number, s.ship_date, s.status, c.code, cs.name;

-- ── Amazon listings summary (all active listings with product info) ──────────
CREATE OR REPLACE VIEW amazon.v_listings_summary AS
SELECT
    ac.account_name,
    ac.marketplace_region,
    l.sku,
    l.asin,
    l.title,
    l.fulfillment_channel,
    l.status,
    l.price,
    l.qty_available         AS amz_qty,
    p.name                  AS product_name,
    p.cost,
    CASE
        WHEN p.cost > 0 AND l.price > 0
        THEN ROUND((l.price - p.cost) / l.price * 100, 2)
    END                     AS margin_pct,
    l.last_synced_at
FROM amazon.listings    l
JOIN amazon.accounts    ac ON ac.id = l.account_id
LEFT JOIN core.products p  ON p.id  = l.product_id
WHERE l.status = 'active';

-- ── Open reconciliation discrepancies (all types, for dashboard) ─────────────
CREATE OR REPLACE VIEW recon.v_open_discrepancies AS
SELECT
    'inventory'             AS domain,
    run_id::TEXT,
    sku                     AS reference_key,
    discrepancy_type,
    resolution_status,
    created_at
FROM recon.inventory_discrepancies
WHERE resolution_status = 'open'

UNION ALL

SELECT
    'order',
    run_id::TEXT,
    channel_order_id,
    discrepancy_type,
    resolution_status,
    created_at
FROM recon.order_discrepancies
WHERE resolution_status = 'open'

UNION ALL

SELECT
    'shipment',
    run_id::TEXT,
    COALESCE(channel_order_id, teapplix_id),
    discrepancy_type,
    resolution_status,
    created_at
FROM recon.shipment_discrepancies
WHERE resolution_status = 'open'

UNION ALL

SELECT
    'financial',
    run_id::TEXT,
    channel_order_id,
    discrepancy_type,
    resolution_status,
    created_at
FROM recon.financial_discrepancies
WHERE resolution_status = 'open';

-- ── Kit component explosion (what components make up each kit) ───────────────
CREATE OR REPLACE VIEW core.v_kit_components AS
SELECT
    kp.sku                  AS kit_sku,
    kp.name                 AS kit_name,
    cp.sku                  AS component_sku,
    cp.name                 AS component_name,
    k.quantity              AS qty_per_kit,
    k.sort_order,
    k.is_active
FROM core.kits          k
JOIN core.products      kp ON kp.id = k.kit_product_id
JOIN core.products      cp ON cp.id = k.component_product_id
ORDER BY kp.sku, k.sort_order;

-- ── Product profitability by channel ────────────────────────────────────────
CREATE OR REPLACE VIEW core.v_product_sales_summary AS
SELECT
    p.sku,
    p.name                  AS product_name,
    o.channel,
    COUNT(DISTINCT o.id)    AS order_count,
    SUM(oi.quantity)        AS units_sold,
    SUM(oi.total)           AS gross_revenue,
    SUM(oi.quantity * p.cost) AS total_cogs,
    SUM(oi.total) - SUM(oi.quantity * p.cost) AS gross_profit,
    MIN(o.ordered_at)       AS first_sale_at,
    MAX(o.ordered_at)       AS last_sale_at
FROM core.order_items       oi
JOIN core.products          p  ON p.id  = oi.product_id
JOIN core.orders            o  ON o.id  = oi.order_id
WHERE o.status NOT IN ('cancelled', 'returned', 'refunded')
GROUP BY p.sku, p.name, o.channel;

-- ── Import queue status (how many rows are pending ETL processing) ───────────
CREATE OR REPLACE VIEW import.v_queue_status AS
SELECT
    'sv_products'           AS staging_table,
    COUNT(*)                AS total_rows,
    SUM(CASE WHEN import_status = 'pending'   THEN 1 ELSE 0 END) AS pending,
    SUM(CASE WHEN import_status = 'processed' THEN 1 ELSE 0 END) AS processed,
    SUM(CASE WHEN import_status = 'error'     THEN 1 ELSE 0 END) AS errors,
    SUM(CASE WHEN import_status = 'skipped'   THEN 1 ELSE 0 END) AS skipped
FROM import.sv_products

UNION ALL

SELECT 'sv_inventory_snapshots',
    COUNT(*),
    SUM(CASE WHEN import_status = 'pending'   THEN 1 ELSE 0 END),
    SUM(CASE WHEN import_status = 'processed' THEN 1 ELSE 0 END),
    SUM(CASE WHEN import_status = 'error'     THEN 1 ELSE 0 END),
    SUM(CASE WHEN import_status = 'skipped'   THEN 1 ELSE 0 END)
FROM import.sv_inventory_snapshots

UNION ALL

SELECT 'sv_transactions',
    COUNT(*),
    SUM(CASE WHEN import_status = 'pending'   THEN 1 ELSE 0 END),
    SUM(CASE WHEN import_status = 'processed' THEN 1 ELSE 0 END),
    SUM(CASE WHEN import_status = 'error'     THEN 1 ELSE 0 END),
    SUM(CASE WHEN import_status = 'skipped'   THEN 1 ELSE 0 END)
FROM import.sv_transactions

UNION ALL

SELECT 'tpx_orders',
    COUNT(*),
    SUM(CASE WHEN import_status = 'pending'   THEN 1 ELSE 0 END),
    SUM(CASE WHEN import_status = 'processed' THEN 1 ELSE 0 END),
    SUM(CASE WHEN import_status = 'error'     THEN 1 ELSE 0 END),
    SUM(CASE WHEN import_status = 'skipped'   THEN 1 ELSE 0 END)
FROM import.tpx_orders

UNION ALL

SELECT 'tpx_shipments',
    COUNT(*),
    SUM(CASE WHEN import_status = 'pending'   THEN 1 ELSE 0 END),
    SUM(CASE WHEN import_status = 'processed' THEN 1 ELSE 0 END),
    SUM(CASE WHEN import_status = 'error'     THEN 1 ELSE 0 END),
    SUM(CASE WHEN import_status = 'skipped'   THEN 1 ELSE 0 END)
FROM import.tpx_shipments;
