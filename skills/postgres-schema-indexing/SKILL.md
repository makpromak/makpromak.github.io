---
name: "postgres-schema-indexing"
description: "Design high-throughput PostgreSQL 16/17 schemas, composite B-Tree/GIN/partial/covering indexes, and zero-downtime migrations. Use when writing SQL schemas, tuning slow queries, indexing foreign keys, or preventing table locks."
version: "1.0.0"
category: "05-backend-api-data"
tags: ["postgresql", "sql", "indexing", "migrations", "query-tuning", "database-architecture", "zero-downtime"]
globs: ["**/*.sql", "**/migrations/**", "**/schema.prisma", "**/drizzle/**/*.ts", "**/alembic/**/*.py"]
---

# PostgreSQL 16/17 Schema, Indexing & Zero-Downtime Migrations

## When to Activate
- Designing or reviewing PostgreSQL tables, constraints, JSONB columns, partitioning, or data types.
- Creating composite B-Tree, partial, covering (`INCLUDE`), or GIN indexes for read-heavy OLTP workloads.
- Writing schema migrations (`CREATE INDEX`, `ALTER TABLE`, adding foreign keys or `NOT NULL` checks) on live production databases.
- Debugging sequential scans, high buffer reads, parent-delete lock contention, or empty query results caused by `NULL` semantics.

## Why Default LLM Output Fails
- **Inverted composite index column order:** LLMs routinely place range columns (`created_at > $1`) ahead of equality columns (`tenant_id = $2, status = $3`), forcing Postgres to scan huge B-Tree subtrees instead of seeking directly to a narrow slice.
- **Unindexed foreign keys:** Postgres automatically indexes `PRIMARY KEY` and `UNIQUE` constraints, never `REFERENCES` columns. Deleting or updating a parent row without an index on the child foreign key triggers a full sequential scan and lock escalation on the child table.
- **Blocking DDL in production migrations:** Running bare `CREATE INDEX` or `ALTER TABLE ... ADD CONSTRAINT` inside a standard migration acquires `SHARE` or `ACCESS EXCLUSIVE` locks that stall reads and writes across the entire application pool.
- **Silent `NOT IN` trap with `NULL`s:** Writing `WHERE id NOT IN (SELECT user_id FROM bans)` silently returns **zero rows** whenever the subquery emits a single `NULL` value because `x <> NULL` evaluates to `UNKNOWN`.
- **Bloated default JSONB indexes:** Using `USING gin (metadata)` defaults to `jsonb_ops`, indexing every key and value path separately instead of the 3x smaller, faster `jsonb_path_ops` operator class when queries only need `@>` containment.

## Production Patterns

### 1. Equality-First Covering & Partial Indexes + Indexed Foreign Keys
Order composite B-Tree keys strictly by **Equality -> Sort -> Range**, attach `INCLUDE` payload columns to unlock heap-free Index-Only Scans (`Heap Fetches: 0`), scope partial predicates (`WHERE deleted_at IS NULL`) to active working sets, and explicitly index every foreign key.

```sql
CREATE TABLE orders (
    id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    tenant_id     uuid NOT NULL REFERENCES tenants(id) ON DELETE RESTRICT,
    customer_id   uuid NOT NULL REFERENCES customers(id) ON DELETE RESTRICT,
    status        text NOT NULL CHECK (status IN ('pending', 'paid', 'shipped', 'canceled')),
    total_cents   bigint NOT NULL CHECK (total_cents >= 0),
    attributes    jsonb NOT NULL DEFAULT '{}'::jsonb,
    created_at    timestamptz NOT NULL DEFAULT now(),
    deleted_at    timestamptz
);

-- 1. Mandatory FK indexes: prevent child sequential scans & locks on parent DELETE/UPDATE
CREATE INDEX idx_orders_tenant_id ON orders (tenant_id);
CREATE INDEX idx_orders_customer_id ON orders (customer_id);

-- 2. Equality (tenant_id, status) -> Sort/Range (created_at DESC) + Covering INCLUDE + Partial filter
CREATE INDEX idx_orders_active_feed
    ON orders (tenant_id, status, created_at DESC)
    INCLUDE (id, customer_id, total_cents)
    WHERE deleted_at IS NULL;

-- 3. Compact GIN index for @> containment queries (e.g. attributes @> '{"tier":"enterprise"}')
CREATE INDEX idx_orders_attributes_gin
    ON orders USING gin (attributes jsonb_path_ops);
```

### 2. `NOT EXISTS` Anti-Join (Eliminating the `NOT IN` NULL Disaster)
Always express anti-joins with `NOT EXISTS`. Unlike `NOT IN`, `NOT EXISTS` uses three-valued boolean logic safely, short-circuits on the first match, and plans clean Hash Anti Joins or Index Nested Loop Anti Joins.

```sql
-- SAFE: Returns unbanned customers accurately even if suspended_accounts.customer_id contains NULLs
SELECT c.id, c.email
FROM customers AS c
WHERE c.tenant_id = $1
  AND NOT EXISTS (
      SELECT 1
      FROM suspended_accounts AS s
      WHERE s.tenant_id = c.tenant_id
        AND s.customer_id = c.id
  );
```

### 3. Lock-Safe Zero-Downtime Migrations (`CONCURRENTLY` + `NOT VALID`)
Guard every DDL session with an explicit `lock_timeout` so a blocked lock fails fast rather than queuing behind a long query and freezing all subsequent traffic behind an `ACCESS EXCLUSIVE` barrier.

```sql
-- Phase 1: Run OUTSIDE a transaction block (autocommit mode)
SET lock_timeout = '2s';
SET statement_timeout = '15min';

CREATE INDEX CONCURRENTLY IF NOT EXISTS idx_invoices_org_due_at
    ON invoices (organization_id, due_at)
    WHERE paid_at IS NULL;

-- Phase 2: Add FK or CHECK constraint without scanning existing rows under ACCESS EXCLUSIVE
BEGIN;
SET LOCAL lock_timeout = '2s';
ALTER TABLE invoices
    ADD CONSTRAINT fk_invoices_organization
    FOREIGN KEY (organization_id) REFERENCES organizations(id)
    NOT VALID;
COMMIT;

-- Phase 3: Validate existing rows under SHARE UPDATE EXCLUSIVE (reads & writes continue!)
ALTER TABLE invoices VALIDATE CONSTRAINT fk_invoices_organization;
```

## Hard Rules (NEVER)
1. **NEVER** run `CREATE INDEX` or `DROP INDEX` without `CONCURRENTLY` on populated production tables.
2. **NEVER** add a `REFERENCES` foreign key without creating a supporting B-Tree index where that FK column is the leading key.
3. **NEVER** use `NOT IN (SELECT ...)` against any nullable column or expression; always use `NOT EXISTS`.
4. **NEVER** place range predicates (`>`, `<`, `BETWEEN`) before equality predicates (`=`) in a composite B-Tree index unless queries exclusively filter by that leading range.
5. **NEVER** execute production `ALTER TABLE` migrations without setting `lock_timeout` (`1s`–`3s`) and retry logic.
6. **NEVER** store monetary amounts as `float4`/`float8` or naive `timestamp without time zone`; always use integer minor units (`bigint`) or `numeric(19,4)` and `timestamptz`.

## Verification Gate
- Run `EXPLAIN (ANALYZE, BUFFERS, WAL)` against representative data volumes (`>= 100k` rows) and confirm `Index Scan` or `Index Only Scan`, zero unexpected `Seq Scan`, and minimal `Rows Removed by Filter`.
- Audit unindexed foreign keys across the schema before merging migrations:
  ```sql
  SELECT conrelid::regclass AS table_name, conname, pg_get_constraintdef(oid)
  FROM pg_constraint c
  WHERE contype = 'f'
    AND NOT EXISTS (
      SELECT 1 FROM pg_index i
      WHERE i.indrelid = c.conrelid AND i.indkey[0] = c.conkey[1]
    );
  ```
- Inspect `pg_indexes` after `CREATE INDEX CONCURRENTLY` to confirm zero `INVALID` indexes remain (`SELECT indexrelid::regclass FROM pg_index WHERE NOT indisvalid;`).

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
