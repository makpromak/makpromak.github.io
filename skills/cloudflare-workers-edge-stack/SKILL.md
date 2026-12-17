---
name: "cloudflare-workers-edge-stack"
description: "Architect resilient Cloudflare Workers, D1, KV, R2, and Durable Objects: stream bodies under the 128MB isolate limit, offload telemetry via ctx.waitUntil, ban mutable module globals, batch D1 queries, and coordinate state."
version: "1.0.0"
category: "08-devops-cloud-containers"
tags: ["cloudflare-workers", "edge-computing", "d1-sqlite", "durable-objects", "r2-storage", "serverless"]
globs: ["wrangler.toml", "wrangler.jsonc", "src/index.ts", "workers/**/*.ts", "functions/**/*.ts"]
---

# Cloudflare Workers, D1, KV, R2 & Durable Objects

## When to Activate
- Building or debugging Cloudflare Workers APIs, Hono edge services, Pages Functions, D1 SQLite schemas, R2 object pipelines, KV caches, or Durable Objects.
- Preventing `Worker exceeded memory limit` (`128MB` V8 isolate ceiling), cross-request tenant data leaks, cancelled background telemetry promises, or slow multi-round-trip D1 queries.
- Choosing the right edge persistence primitive across KV, D1, R2, Queues, and SQLite-backed Durable Objects.

## Why Default LLM Output Fails
- **Cross-request global variable leaks:** Treating a Worker like an isolated single-request AWS Lambda or CGI process and writing `let currentUserId = null` at module scope—Cloudflare multiplexes **many concurrent requests inside the same warm V8 isolate**, leaking tenant A's state into tenant B.
- **Buffering whole payloads in 128MB RAM:** Calling `const bytes = await request.arrayBuffer()` or `await r2Obj.text()` on a 45MB upload/download spikes isolate memory past `128MB` when two requests overlap, killing all active requests in that isolate.
- **Dropped floating promises:** Firing `sendAnalytics(event)` without `ctx.waitUntil(...)` causes the runtime to freeze/terminate the async socket the instant `fetch()` returns its `Response`.
- **Sequential D1 round-trips & misused KV:** Running 6 sequential `await env.DB.prepare(...).run()` statements from an edge PoP far from the primary D1 location adds `6 x 80ms` latency instead of one atomic `env.DB.batch([...])`, or using eventually consistent KV for strict rate limits and counters.

## Production Patterns

### 1. Stateless Request Scope, R2 Streaming & `ctx.waitUntil()` Telemetry
Pass `env` and per-request context explicitly down the call stack, stream R2/HTTP `ReadableStream` bodies zero-copy with conditional ETags, and register background work on `ExecutionContext.waitUntil`.

```ts
// src/index.ts
export interface Env {
  DB: D1Database;
  ASSETS_BUCKET: R2Bucket;
  RATE_LIMITER: DurableObjectNamespace<TenantRateLimiter>;
  AUDIT_ENDPOINT: string;
}

export default {
  async fetch(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
    const url = new URL(request.url);
    const requestId = request.headers.get('cf-ray') ?? crypto.randomUUID();

    // Stream large R2 downloads directly without buffering into the 128MB V8 heap
    if (request.method === 'GET' && url.pathname.startsWith('/files/')) {
      const objectKey = url.pathname.slice('/files/'.length);
      const obj = await env.ASSETS_BUCKET.get(objectKey, {
        onlyIf: request.headers,
      });

      if (!obj) return Response.json({ error: 'NOT_FOUND', requestId }, { status: 404 });
      const headers = new Headers();
      obj.writeHttpMetadata(headers);
      headers.set('etag', obj.httpEtag);
      headers.set('cache-control', 'private, max-age=3600');

      if (!('body' in obj) || !obj.body) {
        return new Response(null, { status: 304, headers });
      }
      return new Response(obj.body, { status: 200, headers });
    }

    // Atomic single-round-trip D1 transaction via env.DB.batch()
    if (request.method === 'POST' && url.pathname === '/v1/orders') {
      const body = (await request.json()) as { tenantId: string; orderId: string; cents: number };
      const limiterStub = env.RATE_LIMITER.get(env.RATE_LIMITER.idFromName(body.tenantId));
      const quota = await limiterStub.consumeToken(body.tenantId, 60, 60_000);
      if (!quota.allowed) {
        return Response.json({ error: 'RATE_LIMITED', retryAfterMs: quota.retryAfterMs }, { status: 429 });
      }

      await env.DB.batch([
        env.DB.prepare(
          'INSERT INTO orders (id, tenant_id, amount_cents, created_at) VALUES (?1, ?2, ?3, unixepoch())',
        ).bind(body.orderId, body.tenantId, body.cents),
        env.DB.prepare(
          'UPDATE tenant_usage SET total_orders = total_orders + 1, updated_at = unixepoch() WHERE tenant_id = ?1',
        ).bind(body.tenantId),
      ]);

      // Non-blocking telemetry guaranteed to finish after HTTP 201 flushes to client
      ctx.waitUntil(
        fetch(env.AUDIT_ENDPOINT, {
          method: 'POST',
          headers: { 'content-type': 'application/json' },
          body: JSON.stringify({ requestId, orderId: body.orderId, tenantId: body.tenantId }),
        }).catch((err) => console.error('audit_dispatch_failed', { requestId, message: String(err) })),
      );

      return Response.json({ ok: true, orderId: body.orderId, requestId }, { status: 201 });
    }

    return Response.json({ error: 'ROUTE_NOT_FOUND', requestId }, { status: 404 });
  },
} satisfies ExportedHandler<Env>;
```

### 2. Single-Threaded Strongly Consistent Coordination with Durable Objects
Whenever you need strict per-tenant rate limiting, sequence counters, distributed locks, or WebSocket rooms, route by deterministic key (`idFromName(tenantId)`) into a Durable Object—never Workers KV.

```ts
// src/rate-limiter.do.ts
import { DurableObject } from 'cloudflare:workers';
import type { Env } from './index';

export class TenantRateLimiter extends DurableObject<Env> {
  private timestamps: number[] = [];

  async consumeToken(
    _tenantId: string,
    maxRequests: number,
    windowMs: number,
  ): Promise<{ allowed: boolean; retryAfterMs: number }> {
    const now = Date.now();
    const cutoff = now - windowMs;
    this.timestamps = this.timestamps.filter((t) => t > cutoff);

    if (this.timestamps.length >= maxRequests) {
      const oldest = this.timestamps[0] ?? now;
      return { allowed: false, retryAfterMs: Math.max(0, oldest + windowMs - now) };
    }

    this.timestamps.push(now);
    return { allowed: true, retryAfterMs: 0 };
  }
}
```

### 3. Edge Storage Selection Matrix
- **Workers KV:** Read-heavy, rarely updated global config/routing tables (`60s` eventual consistency; **max 1 write/sec per key**).
- **D1 (SQLite):** Relational queries, joins, secondary indexes, and batched ACID writes (`env.DB.batch([...])` with `.bind()` parameters).
- **R2:** Large binary objects, media, and exports streamed directly via `ReadableStream` (`0` egress fees).
- **Durable Objects:** Strong consistency, per-entity serialization, sliding-window rate limits, and WebSocket Hibernation (`this.ctx.acceptWebSocket`).

## Hard Rules (NEVER)
- **NEVER store per-request auth tokens, tenant IDs, headers, or mutable clients in module-level global variables.** Scope all request state strictly inside `fetch()` arguments and local variables.
- **NEVER buffer multi-megabyte request or R2 bodies in memory** (`arrayBuffer()`, `blob()`, `text()`) when proxying, hashing, or transforming streams—pipe `ReadableStream` chunks incrementally under the `128MB` isolate cap.
- **NEVER spawn detached promises without wrapping them in `ctx.waitUntil(promise.catch(...))`**, and always attach `.catch()` so background rejections do not surface as unhandled exceptions.
- **NEVER use Workers KV for atomic counters, rate limiting, inventory decrements, or instant session revocation**, and never interpolate raw strings into D1 SQL instead of `.prepare('... ?1').bind(val)`.
- **NEVER perform `Date.now()`, `crypto.randomUUID()`, or `fetch()` at top-level module evaluation scope** (Cloudflare forbids impure I/O during global script startup).

## Verification Gate
1. Confirm `wrangler.toml` / `wrangler.jsonc` pins a current `compatibility_date` and enables `nodejs_compat` only when required Node built-ins are genuinely imported.
2. Audit module-level `let` / `var` / `Map` declarations across `src/` to verify zero per-request state is stored globally.
3. Verify multi-statement D1 writes use `env.DB.batch([...])` and all fire-and-forget tasks sit inside `ctx.waitUntil(...)`.
4. Run `wrangler types` + `tsc --noEmit` + integration tests via `@cloudflare/vitest-pool-workers` against local bindings before `wrangler deploy`.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
