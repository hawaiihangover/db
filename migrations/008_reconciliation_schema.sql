-- =============================================================================
-- 008_reconciliation_schema.sql
-- Reconciliation between Teapplix (shipping/sales) and SkuVault (inventory),
-- and between Amazon settlements and orders.
--
-- Workflow:
--   1. A reconciliation_runs row is created for a date range + type
--   2. ETL compares the two sources and inserts discrepancy rows
--   3. Operations team works through open discrepancies, marking them resolved/accepted
-- =============================================================================

-- ---------------------------------------------------------------------------
-- RECONCILIATION RUNS  (one row per comparison job)
-- ---------------------------------------------------------------------------
CREATE TABLE recon.reconciliation_runs (
    id                  UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    run_type            VARCHAR(50)  NOT NULL
                            CHECK (run_type IN (
                                'inventory_vs_skuvault',
                                'orders_vs_teapplix',
                                'shipments_vs_teapplix',
                                'sales_vs_amazon_settlements',
                                'sales_vs_shopify_payouts',
                                'full'
                            )),
    period_start        DATE,
    period_end          DATE,
    status              VARCHAR(20)  NOT NULL DEFAULT 'running'
                            CHECK (status IN ('running', 'completed', 'failed')),
    total_records       INT,
    matched_count       INT,
    discrepancy_count   INT,
    run_by              VARCHAR(200),
    notes               TEXT,
    started_at          TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    completed_at        TIMESTAMPTZ
);
CREATE INDEX idx_recon_runs_type   ON recon.reconciliation_runs(run_type);
CREATE INDEX idx_recon_runs_period ON recon.reconciliation_runs(period_start, period_end);
CREATE INDEX idx_recon_runs_status ON recon.reconciliation_runs(status);

-- ---------------------------------------------------------------------------
-- INVENTORY DISCREPANCIES  (local inventory.stock vs. SkuVault quantities)
-- variance = local_qty - skuvault_qty (negative means we're showing more than SV)
-- ---------------------------------------------------------------------------
CREATE TABLE recon.inventory_discrepancies (
    id                  UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    run_id              UUID        NOT NULL REFERENCES recon.reconciliation_runs(id) ON DELETE CASCADE,
    warehouse_id        UUID        REFERENCES inventory.warehouses(id) ON DELETE SET NULL,
    product_id          UUID        REFERENCES core.products(id) ON DELETE SET NULL,
    sku                 VARCHAR(100) NOT NULL,
    local_qty           INT,
    skuvault_qty        INT,
    variance            INT GENERATED ALWAYS AS
                            (COALESCE(local_qty, 0) - COALESCE(skuvault_qty, 0)) STORED,
    discrepancy_type    VARCHAR(50)  NOT NULL
                            CHECK (discrepancy_type IN (
                                'qty_mismatch',
                                'sku_not_in_local',
                                'sku_not_in_skuvault',
                                'warehouse_mismatch'
                            )),
    resolution_status   VARCHAR(20)  NOT NULL DEFAULT 'open'
                            CHECK (resolution_status IN ('open', 'resolved', 'accepted', 'escalated')),
    resolved_by         VARCHAR(200),
    resolution_notes    TEXT,
    resolved_at         TIMESTAMPTZ,
    created_at          TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_inv_disc_run    ON recon.inventory_discrepancies(run_id);
CREATE INDEX idx_inv_disc_sku    ON recon.inventory_discrepancies(sku);
CREATE INDEX idx_inv_disc_open   ON recon.inventory_discrepancies(created_at)
    WHERE resolution_status = 'open';

-- ---------------------------------------------------------------------------
-- ORDER DISCREPANCIES  (core.orders vs. Teapplix order export)
-- ---------------------------------------------------------------------------
CREATE TABLE recon.order_discrepancies (
    id                  UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    run_id              UUID        NOT NULL REFERENCES recon.reconciliation_runs(id) ON DELETE CASCADE,
    channel_order_id    VARCHAR(200) NOT NULL,
    order_id            UUID        REFERENCES core.orders(id) ON DELETE SET NULL,
    teapplix_id         VARCHAR(100),
    discrepancy_type    VARCHAR(50)  NOT NULL
                            CHECK (discrepancy_type IN (
                                'missing_in_core',
                                'missing_in_teapplix',
                                'status_mismatch',
                                'amount_mismatch',
                                'tracking_mismatch',
                                'duplicate'
                            )),
    core_value          TEXT,       -- Value as seen in core schema
    teapplix_value      TEXT,       -- Value as seen in Teapplix data
    resolution_status   VARCHAR(20)  NOT NULL DEFAULT 'open'
                            CHECK (resolution_status IN ('open', 'resolved', 'accepted', 'escalated')),
    resolved_by         VARCHAR(200),
    resolution_notes    TEXT,
    resolved_at         TIMESTAMPTZ,
    created_at          TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_ord_disc_run     ON recon.order_discrepancies(run_id);
CREATE INDEX idx_ord_disc_channel ON recon.order_discrepancies(channel_order_id);
CREATE INDEX idx_ord_disc_open    ON recon.order_discrepancies(created_at)
    WHERE resolution_status = 'open';

-- ---------------------------------------------------------------------------
-- SHIPMENT DISCREPANCIES  (shipping.shipments vs. Teapplix shipment export)
-- ---------------------------------------------------------------------------
CREATE TABLE recon.shipment_discrepancies (
    id                  UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    run_id              UUID        NOT NULL REFERENCES recon.reconciliation_runs(id) ON DELETE CASCADE,
    channel_order_id    VARCHAR(200),
    shipment_id         UUID        REFERENCES shipping.shipments(id) ON DELETE SET NULL,
    teapplix_id         VARCHAR(100),
    discrepancy_type    VARCHAR(50)  NOT NULL
                            CHECK (discrepancy_type IN (
                                'missing_locally',
                                'missing_in_teapplix',
                                'tracking_mismatch',
                                'carrier_mismatch',
                                'cost_mismatch',
                                'date_mismatch'
                            )),
    local_value         TEXT,
    teapplix_value      TEXT,
    resolution_status   VARCHAR(20)  NOT NULL DEFAULT 'open'
                            CHECK (resolution_status IN ('open', 'resolved', 'accepted', 'escalated')),
    resolved_by         VARCHAR(200),
    resolution_notes    TEXT,
    resolved_at         TIMESTAMPTZ,
    created_at          TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_ship_disc_run    ON recon.shipment_discrepancies(run_id);
CREATE INDEX idx_ship_disc_order  ON recon.shipment_discrepancies(channel_order_id)
    WHERE channel_order_id IS NOT NULL;
CREATE INDEX idx_ship_disc_open   ON recon.shipment_discrepancies(created_at)
    WHERE resolution_status = 'open';

-- ---------------------------------------------------------------------------
-- FINANCIAL DISCREPANCIES  (core.orders vs. amazon.settlement_items)
-- variance = settlement_amount - order_total (negative means underpaid)
-- ---------------------------------------------------------------------------
CREATE TABLE recon.financial_discrepancies (
    id                  UUID        NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    run_id              UUID        NOT NULL REFERENCES recon.reconciliation_runs(id) ON DELETE CASCADE,
    amazon_account_id   UUID        REFERENCES amazon.accounts(id) ON DELETE SET NULL,
    channel_order_id    VARCHAR(200),
    order_id            UUID        REFERENCES core.orders(id) ON DELETE SET NULL,
    settlement_id       UUID        REFERENCES amazon.settlements(id) ON DELETE SET NULL,
    discrepancy_type    VARCHAR(50)  NOT NULL
                            CHECK (discrepancy_type IN (
                                'order_not_in_settlement',
                                'settlement_no_order',
                                'amount_mismatch',
                                'fee_mismatch'
                            )),
    order_total         NUMERIC(14,4),
    settlement_amount   NUMERIC(14,4),
    variance            NUMERIC(14,4) GENERATED ALWAYS AS
                            (COALESCE(settlement_amount, 0) - COALESCE(order_total, 0)) STORED,
    resolution_status   VARCHAR(20)  NOT NULL DEFAULT 'open'
                            CHECK (resolution_status IN ('open', 'resolved', 'accepted', 'escalated')),
    resolved_by         VARCHAR(200),
    resolution_notes    TEXT,
    resolved_at         TIMESTAMPTZ,
    created_at          TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_fin_disc_run    ON recon.financial_discrepancies(run_id);
CREATE INDEX idx_fin_disc_order  ON recon.financial_discrepancies(channel_order_id)
    WHERE channel_order_id IS NOT NULL;
CREATE INDEX idx_fin_disc_open   ON recon.financial_discrepancies(created_at)
    WHERE resolution_status = 'open';
