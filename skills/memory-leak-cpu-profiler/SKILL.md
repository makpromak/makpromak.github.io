---
name: "memory-leak-cpu-profiler"
description: "Diagnose Node.js and browser memory leaks and CPU event-loop stalls using 3-snapshot heap diffs, listener and cache lifecycle audits, detached DOM inspection, and V8 --cpu-prof flamegraph analysis."
version: "1.0.0"
category: "07-testing-qa-debugging"
tags: ["memory-leak", "profiling", "nodejs", "v8-heap", "flamegraph", "performance"]
globs: ["**/*.ts", "**/*.tsx", "**/*.js", "**/*.mjs"]
---

# Node.js & Browser Memory Leak and CPU Profiler

## When to Activate
- Diagnosing steady RSS / V8 `heapUsed` climbs, container `OOMKilled` restarts (`exit code 137`), `MaxListenersExceededWarning`, or progressive browser tab slowdown.
- Investigating Node.js event-loop lag (`p99` latency spikes under CPU load) or browser main-thread jank (`>50ms` Long Tasks).
- Auditing caches, `EventEmitter` / `AbortSignal` subscriptions, WebSocket registries, timers, and DOM observer lifecycles.

## Why Default LLM Output Fails
- **Raising heap ceilings instead of finding retainers:** Recommending `NODE_OPTIONS="--max-old-space-size=8192"` or container memory bumps merely turns a 2-hour OOM crash into an 8-hour OOM crash with longer GC stop-the-world pauses.
- **Single-snapshot guessing:** Taking one heap snapshot cannot separate legitimate startup caches and JIT warm-up allocations from objects leaking per request.
- **Subtle closure & signal retention bugs:** Attaching `parentSignal.addEventListener('abort', ...)` inside per-item loops on a long-lived `AbortController`, registering `emitter.on()` inside HTTP handlers without `off()` in `finally`, or growing a module-scope `new Map()` without eviction.
- **Blind micro-optimizations without flamegraphs:** Rewriting array methods while missing a synchronous `crypto.pbkdf2Sync`, catastrophic backtracking regex, or repeated `JSON.stringify` of megabyte payloads dominating 85% of CPU self-time.

## Production Patterns

### 1. Automated 3-Snapshot V8 Heap Comparison Harness
Isolate true per-operation leaks from startup noise using the **3-Snapshot Technique**:
1. **Warm up** code paths & JIT -> force GC -> write **Snapshot 1** (baseline).
2. Run suspect workload `N` times -> force GC -> write **Snapshot 2**.
3. Run suspect workload `N` times -> force GC -> write **Snapshot 3**.
In Chrome DevTools (`Memory` -> Load `.heapsnapshot` files), select **Snapshot 3** and switch view to **"Objects allocated between Snapshot 1 and Snapshot 2"**. Every surviving object there was created during batch 1 and **refused to die** even after batch 2 and explicit GC—inspect its **Retainers** tree to find the exact GC root (`Map`, closure, timer, or `EventEmitter`).

```js
// scripts/heap-diff-harness.mjs
// Run with: node --expose-gc scripts/heap-diff-harness.mjs
import v8 from 'node:v8';
import path from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';

async function settleAndCollect() {
  if (typeof global.gc !== 'function') {
    throw new Error('Launch Node with --expose-gc to capture deterministic heap snapshots');
  }
  await delay(50);
  global.gc();
  await delay(50);
  global.gc();
}

export async function captureThreeSnapshotProfile(runWorkloadBatch, iterations = 200) {
  // 1. Warm up JIT, connection pools, and lazy singletons
  for (let i = 0; i < 25; i++) await runWorkloadBatch(i);
  await settleAndCollect();
  const snap1 = v8.writeHeapSnapshot(path.resolve('heap-1-baseline.heapsnapshot'));
  const mem1 = process.memoryUsage().heapUsed;

  // 2. First measured batch (objects surviving past batch 3 are leaked retainers)
  for (let i = 0; i < iterations; i++) await runWorkloadBatch(i);
  await settleAndCollect();
  const snap2 = v8.writeHeapSnapshot(path.resolve('heap-2-mid.heapsnapshot'));
  const mem2 = process.memoryUsage().heapUsed;

  // 3. Second measured batch to confirm monotonic linear retention growth
  for (let i = 0; i < iterations; i++) await runWorkloadBatch(iterations + i);
  await settleAndCollect();
  const snap3 = v8.writeHeapSnapshot(path.resolve('heap-3-final.heapsnapshot'));
  const mem3 = process.memoryUsage().heapUsed;

  console.table({
    baselineMB: +(mem1 / 1048576).toFixed(2),
    afterBatch1MB: +(mem2 / 1048576).toFixed(2),
    afterBatch2MB: +(mem3 / 1048576).toFixed(2),
    bytesPerOpBatch2: Math.round((mem3 - mem2) / iterations),
    snapshots: `${path.basename(snap1)}, ${path.basename(snap2)}, ${path.basename(snap3)}`,
  });
}
```

### 2. Leak-Proof Listener, Timer, Observer & Bounded Cache Lifecycles
Every subscription to a longer-lived target (`EventEmitter`, `AbortSignal`, `window`, `ResizeObserver`, `setInterval`, WebSocket hub) **must** detach in a `finally` block or cleanup disposer, and every in-memory cache must enforce a hard entry cap + TTL.

```ts
// Safe per-request listener & timer cleanup + bounded FIFO/LRU Map eviction
import { EventEmitter, once } from 'node:events';

export async function waitForJobEvent(
  bus: EventEmitter,
  jobId: string,
  parentSignal: AbortSignal,
  timeoutMs = 5_000,
): Promise<unknown> {
  // AbortSignal.any composes timeout + parent cancellation without leaking permanent listeners on parentSignal
  const scopedSignal = AbortSignal.any([parentSignal, AbortSignal.timeout(timeoutMs)]);
  for (;;) {
    const [payload] = await once(bus, 'job:completed', { signal: scopedSignal });
    if ((payload as { jobId?: string })?.jobId === jobId) return payload;
  }
}

export class BoundedTtlCache<K, V> {
  private readonly store = new Map<K, { value: V; expiresAt: number }>();

  constructor(private readonly maxEntries: number, private readonly ttlMs: number) {}

  get(key: K): V | undefined {
    const entry = this.store.get(key);
    if (!entry) return undefined;
    if (Date.now() >= entry.expiresAt) {
      this.store.delete(key);
      return undefined;
    }
    // Refresh LRU recency order in Map insertion sequence
    this.store.delete(key);
    this.store.set(key, entry);
    return entry.value;
  }

  set(key: K, value: V): void {
    if (this.store.has(key)) this.store.delete(key);
    else if (this.store.size >= this.maxEntries) {
      const oldestKey = this.store.keys().next().value;
      if (oldestKey !== undefined) this.store.delete(oldestKey);
    }
    this.store.set(key, { value, expiresAt: Date.now() + this.ttlMs });
  }
}
```

### 3. CPU Flamegraph & Event-Loop Stall Isolation (`--cpu-prof`)
Capture real V8 sampling profiles under load rather than guessing hot paths:
```bash
# Capture 30s of load into a Chrome DevTools / Speedscope compatible .cpuprofile
node --cpu-prof --cpu-prof-dir=./profiles --cpu-prof-interval=250 dist/server.js
```
Open the `.cpuprofile` in [speedscope.app](https://www.speedscope.app/) or Chrome DevTools -> **Left Heavy** / **Bottom-Up** view, sort by **Self Time**, and eliminate synchronous main-thread blockers (`*Sync` fs/crypto/zlib calls, catastrophic `O(2^n)` regexes, or unbatched `JSON.parse`/`structuredClone` inside hot loops).

## Hard Rules (NEVER)
- **NEVER allocate an unbounded module-level `Map`, `Set`, `{}` dictionary, or `[]` array keyed by `userId`, `requestId`, or URL.** Always enforce `maxEntries` eviction or use `WeakMap` when keys are short-lived object references.
- **NEVER attach `.on()` / `.addEventListener()` to a singleton `EventEmitter`, `process`, `window`, or long-lived `AbortSignal` inside a per-request or per-render path** without guaranteed `off()` / `removeEventListener()` / `{ signal }` cleanup.
- **NEVER silence `MaxListenersExceededWarning` with `emitter.setMaxListeners(0)`** unless you have verified via heap snapshot that listener count returns to baseline when connections close.
- **NEVER store detached DOM element references inside global stores or long-lived closures** without disconnecting `ResizeObserver`, `MutationObserver`, and `IntersectionObserver` in component teardown.
- **NEVER ship `"fixes"` for memory or CPU bottlenecks without before-and-after metrics** (`bytesPerOp` heap delta or `Self Time %` / event-loop `p99` lag).

## Verification Gate
1. Run the 3-snapshot harness across 2 consecutive batches of `>= 200` operations and confirm `bytesPerOpBatch2` converges near `0` (`heapUsed` plateaus after GC instead of climbing linearly).
2. Confirm listener counts (`emitter.listenerCount(event)`) and active handles (`process._getActiveHandles?.().length` or `wtfnode`) return to exact baseline after burst load drains.
3. For CPU fixes, compare `--cpu-prof` self-time percentages and verify Node event-loop `p99` delay (`monitorEventLoopDelay` from `node:perf_hooks`) stays `< 20ms` under target RPS.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
