---
name: "vitest-contract-testing"
description: "Build high-signal Vitest and pytest unit and API contract suites with shared Zod/OpenAPI boundary schemas, transactional Postgres rollback fixtures, deterministic fake timers, and error-branch coverage."
version: "1.0.0"
category: "07-testing-qa-debugging"
tags: ["vitest", "contract-testing", "zod", "openapi", "pytest", "unit-testing"]
globs: ["vitest.config.ts", "**/*.test.ts", "**/*.test.tsx", "tests/**/*.py"]
---

# Vitest & API Contract Testing Architecture

## When to Activate
- Authoring or reviewing Vitest (`*.test.ts`) or `pytest` unit, service, and API boundary test suites.
- Preventing silent backend-to-frontend payload drift across REST, RPC, webhook, or queue message boundaries.
- Replacing brittle, high-maintenance ORM/fetch mock chains with fast transactional database fixtures and deterministic clock controls.

## Why Default LLM Output Fails
- **Tautological over-mocking:** Default generated tests mock Prisma/Drizzle/SQLAlchemy methods (`vi.mocked(db.user.findUnique).mockResolvedValue(...)`) and then assert that the service returns the exact mocked object—proving nothing about SQL constraints, joins, nullability, or serialization.
- **Unverified hand-typed fixtures:** Frontend tests hardcode `{ userId: "1", plan: "pro" }` after the backend renamed `userId` to `account_id` and `plan` to `tier`. Both test suites stay 100% green while production throws runtime parsing errors.
- **Wall-clock time flakiness:** Tests relying on `new Date()` or real `setTimeout` fail on UTC midnight boundaries, leap days, or DST transitions and waste seconds waiting on retry backoff timers.
- **Happy-path tunnel vision:** Asserting only `200 OK` responses while leaving `400` validation rejections, `409` idempotency conflicts, expired tokens, and partial upstream failures completely untested.

## Production Patterns

### 1. Shared Zod Boundary Contract Testing (Producer + Consumer Parity)
Define strict wire schemas once (or generate them from OpenAPI) and validate **both** the server route handler's serialized HTTP JSON response and the client SDK's parser against the identical schema—including structured error envelopes.

```ts
// packages/contracts/src/invoice.contract.ts
import { z } from 'zod';

export const InvoiceDtoSchema = z.strictObject({
  id: z.string().uuid(),
  organizationId: z.string().uuid(),
  amountCents: z.number().int().nonnegative(),
  currency: z.enum(['USD', 'EUR', 'GBP']),
  status: z.enum(['draft', 'open', 'paid', 'void']),
  issuedAt: z.string().datetime(),
});

export const ApiErrorEnvelopeSchema = z.strictObject({
  error: z.strictObject({
    code: z.enum(['VALIDATION_FAILED', 'CONFLICT', 'UNAUTHORIZED', 'NOT_FOUND']),
    message: z.string().min(1),
    requestId: z.string().min(8),
  }),
});

export type InvoiceDto = z.infer<typeof InvoiceDtoSchema>;
```

```ts
// apps/api/src/routes/invoices.contract.test.ts
import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest';
import { InvoiceDtoSchema, ApiErrorEnvelopeSchema } from '@acme/contracts/invoice';
import { buildTestApp } from '../test-utils/app';
import { withRollbackTx } from '../test-utils/db-tx';

describe('POST /v1/invoices contract', () => {
  beforeEach(() => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date('2026-03-29T01:30:00.000Z')); // DST boundary timestamp
  });

  afterEach(() => {
    vi.useRealTimers();
  });

  it('emits wire JSON matching InvoiceDtoSchema with no undeclared keys', async () => {
    await withRollbackTx(async (tx) => {
      const app = buildTestApp({ db: tx });
      const org = await app.seedOrganization({ name: 'Acme Freight' });

      const res = await app.request('/v1/invoices', {
        method: 'POST',
        headers: { 'content-type': 'application/json', 'Idempotency-Key': 'idem-8f12c9a1' },
        body: JSON.stringify({ organizationId: org.id, amountCents: 14900, currency: 'USD' }),
      });

      expect(res.status).toBe(201);
      const parsed = InvoiceDtoSchema.parse(await res.json());
      expect(parsed.amountCents).toBe(14900);
      expect(parsed.issuedAt).toBe('2026-03-29T01:30:00.000Z');
    });
  });

  it('returns canonical 400 error envelope on negative amountCents', async () => {
    await withRollbackTx(async (tx) => {
      const app = buildTestApp({ db: tx });
      const res = await app.request('/v1/invoices', {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ organizationId: 'not-a-uuid', amountCents: -50, currency: 'USD' }),
      });

      expect(res.status).toBe(400);
      const err = ApiErrorEnvelopeSchema.parse(await res.json());
      expect(err.error.code).toBe('VALIDATION_FAILED');
    });
  });
});
```

### 2. Transactional Postgres Rollback Wrapper (Zero ORM Mocking)
Execute repository and service queries against a real local/CI Postgres container inside a `SAVEPOINT` or rolled-back transaction so foreign keys, unique indexes, `CHECK` constraints, and JSONB operators are genuinely exercised in `<15ms` per test.

```ts
// apps/api/src/test-utils/db-tx.ts
import { Pool, PoolClient } from 'pg';
import { drizzle, NodePgDatabase } from 'drizzle-orm/node-postgres';

const pool = new Pool({ connectionString: process.env.TEST_DATABASE_URL });

class RollbackSignal extends Error {}

export async function withRollbackTx<T>(fn: (db: NodePgDatabase) => Promise<T>): Promise<T | undefined> {
  const client: PoolClient = await pool.connect();
  let result: T | undefined;
  try {
    await client.query('BEGIN');
    const txDb = drizzle(client);
    result = await fn(txDb);
    throw new RollbackSignal();
  } catch (err) {
    await client.query('ROLLBACK');
    if (!(err instanceof RollbackSignal)) throw err;
    return result;
  } finally {
    client.release();
  }
}
```

### 3. Deterministic Retry & Timer Testing Without Real Sleeps
When testing exponential backoff, rate-limit windows, or token expiry, combine `vi.useFakeTimers()` with `vi.advanceTimersByTimeAsync(ms)`—and mock external HTTP upstreams at the `fetch` transport boundary via MSW (`msw/node`), never by stubbing internal helper functions.

## Hard Rules (NEVER)
- **NEVER mock your own ORM, SQL query builder, or internal pure domain modules.** Mock only external network boundaries (Stripe, OpenAI, SMTP, S3), system clocks, or OS entropy when determinism requires it.
- **NEVER maintain duplicate hand-written mock JSON payloads** on the frontend that are not parsed through the shared Zod/OpenAPI contract schema (`Schema.parse(fixture)`).
- **NEVER use `z.object()` without `.strict()` (or `z.strictObject()`) in API output contract assertions**—loose parsing silently ignores extra leaked fields like `passwordHash` or `internalNotes`.
- **NEVER leak `vi.useFakeTimers()`, environment variable mutations, or MSW `server.use(...)` overrides across tests.** Always restore them in `afterEach` (`vi.useRealTimers()`, `vi.unstubAllEnvs()`, `server.resetHandlers()`).
- **NEVER ship a suite that tests only the `2xx` happy path.** Every endpoint or domain command requires explicit assertions for invalid input, unauthorized access, duplicate/conflict state, and boundary values (`0`, empty list, max length, UTC midnight).

## Verification Gate
1. Confirm every mocked frontend API fixture runs `ContractSchema.parse(mockPayload)` so any backend schema change breaks consumer tests immediately at compile/test time.
2. Mutate one production field or constraint intentionally (e.g., rename a response property or violate a DB `UNIQUE` constraint) and verify the test suite fails loudly.
3. Run `vitest run --shuffle` (or `pytest --random-order`) to prove zero hidden state leakage between test cases.
4. Check suite execution speed: unit + contract tests should avoid real network calls and `setTimeout` sleeps, keeping individual pure/contract specs under `50ms`.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
