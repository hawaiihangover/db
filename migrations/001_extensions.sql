-- =============================================================================
-- 001_extensions.sql
-- Enable required PostgreSQL extensions and create schema namespaces
-- =============================================================================

-- Extensions
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";     -- gen_random_uuid() for PKs
CREATE EXTENSION IF NOT EXISTS "pg_trgm";       -- trigram indexes for fuzzy SKU/name search
CREATE EXTENSION IF NOT EXISTS "btree_gin";     -- composite GIN indexes
CREATE EXTENSION IF NOT EXISTS "ltree";         -- hierarchical category paths

-- Schema namespaces
CREATE SCHEMA IF NOT EXISTS core;        -- Products, customers, orders, vendors, POs
CREATE SCHEMA IF NOT EXISTS inventory;   -- Warehouses, locations, stock levels, transactions
CREATE SCHEMA IF NOT EXISTS amazon;      -- Amazon listings, orders, settlements, fees
CREATE SCHEMA IF NOT EXISTS shopify;     -- Shopify stores, products, orders, customers
CREATE SCHEMA IF NOT EXISTS shipping;    -- Carriers, shipments, Teapplix integration, returns
CREATE SCHEMA IF NOT EXISTS import;      -- Staging tables for historical data ingestion
CREATE SCHEMA IF NOT EXISTS recon;       -- Reconciliation between Teapplix and SkuVault
