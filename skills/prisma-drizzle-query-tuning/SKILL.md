---
name: "prisma-drizzle-query-tuning"
description: "Eliminate N+1 loops, wide SELECT * hydration, slow OFFSET pagination, transaction lock contention, and serverless pool exhaustion in Prisma and Drizzle ORM. Use when writing TypeScript database queries or scaling pooled Postgres."
version: "1.0.0"
category: "05-backend-api-data"
tags: ["prisma", "drizzle-orm", "typescript", "postgresql", "query-optimization", "pgbouncer", "pagination"]
globs: ["**/schema.prisma", "**/drizzle/**/*.ts", "**/db/**/*.ts", "**/repositories/**/*.ts", "**/*.ts"]
---

# Prisma & Drizzle ORM Query Tuning & Connection Pooling

## When to Activate
- Writing or reviewing Prisma Client or Drizzle ORM queries, joins, aggregations, and batch mutations.
- Fixing high database latency, `N+1` query waterfalls, oversized memory allocations, or `OFFSET` pagination slowdowns.
- Designing multi-step transactional writes (`prisma.$transaction`, `db.transaction`) that interact with external APIs.
- Deploying TypeScript backends or serverless functions (Vercel, AWS Lambda, Cloudflare Hyperdrive) behind PgBouncer or Supavisor.

## Why Default LLM Output Fails
- **`N+1` queries inside `.map()` / `for...of` loops:** LLMs routinely fetch a parent array and then execute `await db.query...` per element, turning 1 list endpoint into 101 sequential network round-trips.
- **Implicit `SELECT *` hydration:** Calling `prisma.user.findMany({ include: { posts: true } })` or `db.select().from(posts)` pulls every wide `text`/`jsonb` column over the wire when the UI only renders three fields.
- **External HTTP calls inside interactive transactions:** Placing `await stripe.paymentIntents.create(...)` or `await sendEmail(...)` inside `db.transaction(async (tx) => ...)` holds row locks and pins a pooled database connection for the entire duration of third-party network latency.
- **Prepared statement crashes in transaction pooling:** Deploying default Prisma or `postgres-js` clients against PgBouncer/Supavisor transaction mode (`:6543`) without disabling named prepared statements triggers `prepared statement "s0" already exists` errors under concurrency.

## Production Patterns

### 1. Drizzle ORM: Explicit Column Projection, Single-Query Joins, Keyset Pagination & PgBouncer Setup
Configure `postgres-js` with `prepare: false` for transaction-mode poolers, project only required columns, join related entities in one SQL round-trip, and paginate via composite `(createdAt, id)` keyset predicates.

```typescript
import postgres from "postgres";
import { and, desc, eq, lt, or } from "drizzle-orm";
import { drizzle } from "drizzle-orm/postgres-js";
import { authors, articles } from "./schema";

// Transaction-mode PgBouncer/Supavisor safe singleton (prepare: false is mandatory on :6543)
const globalForDb = globalThis as unknown as { sqlClient?: ReturnType<typeof postgres> };
const sqlClient =
  globalForDb.sqlClient ??
  postgres(process.env.DATABASE_URL!, {
    prepare: false,
    max: process.env.VERCEL ? 1 : 10,
    idle_timeout: 20,
    connect_timeout: 5,
  });
if (process.env.NODE_ENV !== "production") globalForDb.sqlClient = sqlClient;

export const db = drizzle(sqlClient);

export async function listPublishedArticles(params: {
  tenantId: string;
  limit: number;
  cursor?: { createdAt: Date; id: string };
}) {
  const pageSize = Math.min(Math.max(params.limit, 1), 100);
  const cursorFilter = params.cursor
    ? or(
        lt(articles.createdAt, params.cursor.createdAt),
        and(eq(articles.createdAt, params.cursor.createdAt), lt(articles.id, params.cursor.id))
      )
    : undefined;

  // Single SQL query, explicit narrow column projection (zero SELECT * bloat), composite keyset seek
  const rows = await db
    .select({
      id: articles.id,
      title: articles.title,
      slug: articles.slug,
      createdAt: articles.createdAt,
      authorName: authors.displayName,
    })
    .from(articles)
    .innerJoin(authors, eq(articles.authorId, authors.id))
    .where(and(eq(articles.tenantId, params.tenantId), eq(articles.status, "published"), cursorFilter))
    .orderBy(desc(articles.createdAt), desc(articles.id))
    .limit(pageSize + 1);

  const hasMore = rows.length > pageSize;
  const items = rows.slice(0, pageSize);
  const last = items.at(-1);
  return {
    items,
    nextCursor: hasMore && last ? { createdAt: last.createdAt, id: last.id } : null,
  };
}
```

### 2. Prisma: Narrow `select` + Join Load Strategy & Outbox-Safe Short Transactions
Keep interactive `$transaction` blocks strictly under `2,000 ms`, perform zero external HTTP I/O inside `tx`, and persist an outbox row atomically so a worker dispatches third-party calls outside the DB lock window.

```typescript
import { PrismaClient } from "@prisma/client";

export async function captureOrderAndEnqueueReceipt(
  prisma: PrismaClient,
  input: { orderId: string; tenantId: string; paymentRef: string }
) {
  // Step 1: Any external network verification happens BEFORE opening the DB transaction
  // Step 2: Atomic DB state mutation + transactional outbox insert with tight timeouts
  return prisma.$transaction(
    async (tx) => {
      const updated = await tx.order.update({
        where: { id: input.orderId, tenantId: input.tenantId, status: "PENDING" },
        data: { status: "PAID", paymentRef: input.paymentRef, paidAt: new Date() },
        select: { id: true, customerId: true, totalCents: true, paidAt: true },
      });

      await tx.outboxEvent.create({
        data: {
          aggregateType: "order",
          aggregateId: updated.id,
          eventType: "order.paid",
          payload: { orderId: updated.id, customerId: updated.customerId },
        },
        select: { id: true },
      });

      return updated;
    },
    { maxWait: 2000, timeout: 4000 }
  );
}
```

## Hard Rules (NEVER)
1. **NEVER** execute `prisma.<model>.*` or `db.select()` inside a `for` / `while` / `.map()` loop; batch with `inArray` / `{ in: ids }` or a single relational `JOIN`.
2. **NEVER** omit explicit column selection (`select`) on list or high-QPS endpoints, especially on tables containing `jsonb`, `text`, or embedding vectors.
3. **NEVER** `await` external HTTP requests (Stripe, OpenAI, Resend, S3, webhooks) inside `prisma.$transaction` or `db.transaction`.
4. **NEVER** use `skip` / `OFFSET` pagination past page 5 (`> 250` rows) on user-facing feeds; enforce indexed keyset cursor pagination.
5. **NEVER** connect serverless functions directly to raw Postgres port `5432` without a transaction pooler (`?pgbouncer=true` for Prisma + separate `directUrl` for `prisma migrate`, or `prepare: false` for Drizzle `postgres-js`).

## Verification Gate
- Enable query count assertions in integration tests: assert every list/detail API endpoint executes a constant `O(1)` number of SQL statements (`1` or `2`) regardless of whether the fixture contains `5` or `50` child records.
- Inspect generated SQL logs (`log: ['query']` in Prisma / `logger: true` in Drizzle) to verify zero `SELECT *` wildcards and zero `OFFSET` clauses on hot routes.
- Confirm `schema.prisma` specifies both `url = env("DATABASE_URL")` (pooled) and `directUrl = env("DIRECT_URL")` (direct for DDL) when running on pooled Postgres.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
