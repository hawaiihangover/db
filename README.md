# HH Database

PostgreSQL retail database schema for a multi-channel e-commerce business selling on Amazon and Shopify, using SkuVault for inventory management and Teapplix for shipping.

---

## Schema Overview

The database is organized into **7 PostgreSQL schemas**:

| Schema | Purpose |
|--------|---------|
| `core` | Products, kits, brands, categories, customers, orders, vendors, purchase orders, returns |
| `inventory` | Warehouses, bin locations, stock levels, inventory transaction ledger, SkuVault integration |
| `amazon` | Seller accounts, listings, orders, FBA inventory, settlements, fees |
| `shopify` | Stores, products, variants, customers, orders, refunds, payouts |
| `shipping` | Carriers, shipments, Teapplix integration |
| `import` | Staging tables for historical data ingestion (SkuVault + Teapplix) |
| `recon` | Reconciliation runs and discrepancy tracking |

---

## Table Summary

### `core` schema
| Table | Description |
|-------|-------------|
| `brands` | Product brands |
| `categories` | Hierarchical product categories (ltree) |
| `vendors` | Suppliers / manufacturers |
| `products` | All products: simple, variant, kit, bundle |
| `product_attributes` | EAV flexible attributes per product |
| `product_images` | Product image URLs |
| `kits` | Kit/bundle → component product mappings |
| `customers` | Unified customer records across channels |
| `customer_addresses` | Shipping and billing addresses |
| `orders` | Canonical orders (channel-agnostic) |
| `order_status_history` | Full order status audit trail |
| `order_items` | Order line items |
| `purchase_orders` | Vendor purchase orders |
| `purchase_order_items` | PO line items |
| `returns` | RMA / return records |
| `return_items` | Return line items with condition and disposition |

### `inventory` schema
| Table | Description |
|-------|-------------|
| `warehouses` | Warehouse locations |
| `warehouse_locations` | Bin-level locations within warehouses |
| `stock` | Current stock levels per SKU per warehouse |
| `stock_locations` | Bin-level stock breakdown |
| `transactions` | Immutable inventory movement ledger |
| `skuvault_products` | SkuVault product ID mapping |
| `skuvault_warehouses` | SkuVault warehouse name mapping |

### `amazon` schema
| Table | Description |
|-------|-------------|
| `accounts` | Amazon seller accounts (multi-marketplace) |
| `listings` | ASIN + SKU listings per account |
| `orders` | Amazon-specific order metadata |
| `order_items` | Amazon order line items |
| `order_fees` | Per-item FBA/referral fee tracking |
| `fba_inventory` | Daily FBA stock snapshots per fulfillment center |
| `settlements` | Amazon disbursement reports |
| `settlement_items` | Individual settlement line items |

### `shopify` schema
| Table | Description |
|-------|-------------|
| `stores` | Shopify stores (multi-store) |
| `products` | Shopify product records |
| `product_variants` | Shopify variants mapped to internal SKUs |
| `customers` | Shopify customer records |
| `orders` | Shopify-specific order metadata |
| `order_items` | Shopify order line items |
| `refunds` | Shopify refunds |
| `payouts` | Shopify Payments disbursements |
| `payout_transactions` | Individual payout line items |

### `shipping` schema
| Table | Description |
|-------|-------------|
| `carriers` | Carrier lookup (UPS, USPS, FedEx, DHL) |
| `carrier_services` | Service levels per carrier |
| `shipments` | Shipment records (one order can have multiple) |
| `shipment_items` | Which SKUs/quantities are in each shipment |
| `teapplix_accounts` | Teapplix account references |
| `teapplix_orders` | Teapplix-specific order metadata |

### `import` schema
| Table | Description |
|-------|-------------|
| `import_batches` | Log of every import run (file or API) |
| `sv_products` | SkuVault product export staging |
| `sv_inventory_snapshots` | SkuVault inventory quantity staging |
| `sv_transactions` | SkuVault transaction history staging |
| `tpx_orders` | Teapplix order export staging |
| `tpx_shipments` | Teapplix shipment export staging |

### `recon` schema
| Table | Description |
|-------|-------------|
| `reconciliation_runs` | Reconciliation job metadata |
| `inventory_discrepancies` | Local stock vs. SkuVault variances |
| `order_discrepancies` | Core orders vs. Teapplix order data |
| `shipment_discrepancies` | Local shipments vs. Teapplix shipment data |
| `financial_discrepancies` | Amazon settlements vs. order totals |

---

## Views

| View | Schema | Description |
|------|--------|-------------|
| `v_stock_summary` | `inventory` | Current stock with reorder flags |
| `v_order_summary` | `core` | Orders with shipment and channel info |
| `v_kit_components` | `core` | Kit SKU to component SKU explosion |
| `v_product_sales_summary` | `core` | Units sold and gross profit by product + channel |
| `v_listings_summary` | `amazon` | Active Amazon listings with margin % |
| `v_open_discrepancies` | `recon` | All unresolved reconciliation discrepancies |
| `v_queue_status` | `import` | ETL import queue counts by staging table |

---

## Applying Migrations

Run migrations in order against your target database:

```bash
psql -U <user> -d <database> -f migrations/001_extensions.sql
psql -U <user> -d <database> -f migrations/002_core_schema.sql
psql -U <user> -d <database> -f migrations/003_inventory_schema.sql
psql -U <user> -d <database> -f migrations/004_amazon_schema.sql
psql -U <user> -d <database> -f migrations/005_shopify_schema.sql
psql -U <user> -d <database> -f migrations/006_shipping_schema.sql
psql -U <user> -d <database> -f migrations/007_import_schema.sql
psql -U <user> -d <database> -f migrations/008_reconciliation_schema.sql
psql -U <user> -d <database> -f migrations/009_triggers_indexes_views.sql
```

Or as a single command:

```bash
for f in migrations/00*.sql; do psql -U <user> -d <database> -f "$f"; done
```

---

## Design Decisions

- **UUID primary keys** — `gen_random_uuid()` on all tables; safe for distributed inserts and external ID mapping
- **Schema namespacing** — Logical separation while keeping full JOIN capability within a single database
- **Canonical order model** — `core.orders` is channel-agnostic; `amazon.orders` and `shopify.orders` link back with channel-specific fields
- **Immutable inventory ledger** — `inventory.transactions` is append-only; `inventory.stock` is the live materialized summary
- **Kit architecture** — `core.kits` maps kit SKUs to component SKUs; inventory deductions operate at the component level
- **Snapshot denormalization** — Shipping addresses on orders and shipments are stored as columns (not FK references) for legal immutability
- **Staged imports** — All raw data lands in `import.*` staging tables first; ETL processes rows idempotently using `import_status`
- **Reconciliation as a feature** — `recon.*` tables treat discrepancy resolution as a first-class workflow with status tracking
- **NUMERIC for money** — All financial columns use `NUMERIC(12,4)` or `NUMERIC(14,4)`; never FLOAT
- **TIMESTAMPTZ everywhere** — All timestamps stored in UTC

---

## Conventions

| Convention | Value |
|-----------|-------|
| Primary keys | `UUID DEFAULT gen_random_uuid()` |
| Timestamps | `TIMESTAMPTZ NOT NULL DEFAULT NOW()` |
| Auto-update | `updated_at` managed by `core.set_updated_at()` trigger |
| Money | `NUMERIC(12,4)` for prices, `NUMERIC(14,4)` for settlement totals |
| Soft delete | `is_active BOOLEAN DEFAULT TRUE` |
| Status fields | Constrained with `CHECK` against a fixed set of values |
