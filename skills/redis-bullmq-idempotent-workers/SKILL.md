---
name: "redis-bullmq-idempotent-workers"
description: "Engineer crash-safe, at-least-once background job queues with Redis, BullMQ, and Celery. Use when processing async webhooks, emails, billing tasks, distributed locks, exponential backoff retries, or graceful container shutdowns."
version: "1.0.0"
category: "05-backend-api-data"
tags: ["redis", "bullmq", "queues", "idempotency", "distributed-locks", "background-workers", "reliability"]
globs: ["**/workers/**/*.ts", "**/queues/**/*.ts", "**/jobs/**/*.ts", "**/tasks/**/*.py"]
---

# Redis & BullMQ Idempotent Background Workers

## When to Activate
- Designing background job queues, delayed schedulers, webhook processors, email/notification dispatchers, or AI batch pipelines with BullMQ, Redis, or Celery.
- Preventing duplicate side effects (double charges, duplicate emails, repeated webhook deliveries) across automatic retries and worker restarts.
- Implementing Redis distributed mutual-exclusion locks or concurrency throttles across multiple worker replicas.
- Wiring `SIGTERM` graceful container shutdowns in Docker, Kubernetes, Railway, or ECS.

## Why Default LLM Output Fails
- **Assuming exactly-once execution:** BullMQ, Celery, SQS, and Redis streams guarantee **at-least-once** delivery. If a worker crashes after sending an email or charging a card—but before acknowledging job completion—the queue retries the job and fires the side effect a second time.
- **Unsafe `DEL` on distributed locks:** LLMs frequently write `SET lock 1 NX EX 10` followed by unconditional `redis.del("lock")` in `finally`. If Worker A pauses beyond `10s`, Worker B acquires the lock, and Worker A wakes up and deletes Worker B's active lock.
- **Unbounded Redis memory growth & wrong eviction policy:** Stuffing multi-megabyte payloads into job data without `removeOnComplete` / `removeOnFail` caps—or running BullMQ against a Redis instance configured with `allkeys-lru` instead of `noeviction`—corrupts active queue metadata silently.
- **Retry storms without jitter or error classification:** Retrying `400 Bad Request` validation failures 10 times at a fixed delay hammers downstream services during incidents.

## Production Patterns

### 1. Deterministic `jobId`, Atomic Ledger Idempotency, Jittered Backoff & Graceful `SIGTERM` Drain
Pass thin reference payloads (`{ invoiceId }`), enforce `UnrecoverableError` on permanent 4xx bugs, apply exponential backoff with full random jitter, and drain active jobs cleanly on `SIGTERM`.

```typescript
import IORedis from "ioredis";
import { Queue, UnrecoverableError, Worker, type Job } from "bullmq";

export interface InvoiceEmailJob {
  invoiceId: string;
  tenantId: string;
}

const connection = new IORedis(process.env.REDIS_QUEUE_URL!, {
  maxRetriesPerRequest: null, // Mandatory for BullMQ blocking commands
  enableReadyCheck: true,
});

export const invoiceEmailQueue = new Queue<InvoiceEmailJob>("invoice-email", {
  connection,
  defaultJobOptions: {
    attempts: 6,
    backoff: { type: "custom" },
    removeOnComplete: { age: 3600, count: 2000 },
    removeOnFail: { age: 7 * 86400, count: 5000 }, // Retain failed jobs as inspectable DLQ
  },
});

export async function enqueueInvoiceEmail(data: InvoiceEmailJob) {
  // Deterministic jobId prevents duplicate enqueues while a matching job is waiting/active
  await invoiceEmailQueue.add("send-receipt", data, {
    jobId: `invoice-receipt-${data.tenantId}-${data.invoiceId}`,
  });
}

export function startInvoiceWorker(deps: {
  claimIdempotencySlot: (key: string) => Promise<"CLAIMED" | "ALREADY_COMPLETED">;
  markCompleted: (key: string, providerId: string) => Promise<void>;
  releaseFailedClaim: (key: string) => Promise<void>;
  sendProviderEmail: (job: InvoiceEmailJob, idempotencyKey: string) => Promise<{ id: string; status: number }>;
  alertDeadLetter: (job: Job<InvoiceEmailJob>, err: Error) => Promise<void>;
}) {
  const worker = new Worker<InvoiceEmailJob>(
    "invoice-email",
    async (job) => {
      const ledgerKey = `email:invoice:${job.data.invoiceId}`;
      const claim = await deps.claimIdempotencySlot(ledgerKey);
      if (claim === "ALREADY_COMPLETED") return { skipped: true };

      try {
        const res = await deps.sendProviderEmail(job.data, ledgerKey);
        if (res.status >= 400 && res.status < 500 && res.status !== 429) {
          throw new UnrecoverableError(`Permanent 4xx rejection (${res.status})`);
        }
        await deps.markCompleted(ledgerKey, res.id);
        return { providerMessageId: res.id };
      } catch (err) {
        await deps.releaseFailedClaim(ledgerKey);
        throw err;
      }
    },
    {
      connection,
      concurrency: 10,
      lockDuration: 30_000,
      settings: {
        // Full-jitter exponential backoff: random(0, min(60s, 1s * 2^attempt))
        backoffStrategy: (attemptsMade: number) => {
          const capMs = Math.min(60_000, 1000 * 2 ** attemptsMade);
          return Math.floor(Math.random() * capMs);
        },
      },
    }
  );

  worker.on("failed", async (job, err) => {
    if (job && (job.attemptsMade >= (job.opts.attempts ?? 1) || err instanceof UnrecoverableError)) {
      await deps.alertDeadLetter(job, err);
    }
  });

  const shutdown = async (signal: string) => {
    console.info(JSON.stringify({ event: "worker_draining", signal }));
    await worker.close(); // Stops pulling new jobs and awaits in-flight jobs
    await invoiceEmailQueue.close();
    await connection.quit();
    process.exit(0);
  };
  process.once("SIGTERM", () => void shutdown("SIGTERM"));
  process.once("SIGINT", () => void shutdown("SIGINT"));
  return worker;
}
```

### 2. Lua-Atomic Distributed Lock (`SET NX PX` + Compare-And-Delete)
Acquire locks with a cryptographically random fencing token and release exclusively via an atomic Lua compare-and-delete script.

```typescript
import { randomUUID } from "node:crypto";
import type IORedis from "ioredis";

const RELEASE_LOCK_LUA = `
if redis.call("get", KEYS[1]) == ARGV[1] then
  return redis.call("del", KEYS[1])
else
  return 0
end
`;

export async function withDistributedLock<T>(
  redis: IORedis,
  resourceKey: string,
  ttlMs: number,
  fn: () => Promise<T>
): Promise<T | null> {
  const lockKey = `lock:${resourceKey}`;
  const ownerToken = randomUUID();
  const acquired = await redis.set(lockKey, ownerToken, "PX", ttlMs, "NX");
  if (acquired !== "OK") return null;

  try {
    return await fn();
  } finally {
    await redis.eval(RELEASE_LOCK_LUA, 1, lockKey, ownerToken);
  }
}
```

## Hard Rules (NEVER)
1. **NEVER** execute non-idempotent external side effects (billing charges, emails, SMS, webhooks) inside a queue worker without a persistent idempotency ledger check + downstream provider `Idempotency-Key`.
2. **NEVER** release a Redis distributed lock with bare `redis.del(key)`; always verify the unique owner token atomically via Lua `eval`.
3. **NEVER** pass large binary blobs, full documents, or unencrypted PII inside Redis job JSON (`job.data` should stay `< 4 KB` of IDs and metadata).
4. **NEVER** point BullMQ at a Redis instance using `allkeys-lru` / `volatile-lru`; queue Redis instances must enforce `maxmemory-policy noeviction`.
5. **NEVER** let container orchestrators `SIGKILL` workers ungracefully; always trap `SIGTERM`, call `await worker.close()`, and size `terminationGracePeriodSeconds` above `lockDuration`.

## Verification Gate
- Re-run the exact same job payload twice in an integration test and assert the external side-effect mock is invoked **exactly once** while the second run exits cleanly as a deduplicated no-op.
- Verify Redis server configuration (`INFO memory`) reports `maxmemory_policy:noeviction` and `maxRetriesPerRequest: null` on the BullMQ connection.
- Send `SIGTERM` to a worker mid-job and confirm the active job finishes cleanly before process exit `0`.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
