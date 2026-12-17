---
name: "opentelemetry-structured-observability"
description: "Instrument production services with OpenTelemetry traces, W3C traceparent context propagation across HTTP and queues, PII-redacted JSON logs correlated by trace_id, bounded-cardinality metrics, and SLO burn-rate alerts."
version: "1.0.0"
category: "08-devops-cloud-containers"
tags: ["opentelemetry", "observability", "structured-logging", "prometheus", "distributed-tracing", "sre"]
globs: ["**/instrumentation.ts", "**/telemetry.ts", "**/logger.ts", "**/otel*.yml", "**/*.ts"]
---

# OpenTelemetry & Structured Observability

## When to Activate
- Setting up or auditing OpenTelemetry (`@opentelemetry/sdk-node`, Python OTel SDK), structured JSON logging (`pino` / `structlog`), Prometheus/OTLP metrics, or production alerting rules.
- Connecting distributed traces across HTTP gateways, background queue workers (BullMQ, SQS, Kafka), and outbound RPCs via W3C `traceparent`.
- Eliminating PII/token leaks in logs and preventing high-cardinality metric explosions in Prometheus, Datadog, or Grafana Cloud.

## Why Default LLM Output Fails
- **Unstructured string logs & swallowed stack traces:** Emitting `console.log(\`Payment failed for \${email}: \${err}\`)` loses machine queryability, leaks raw customer PII, and serializes `JSON.stringify(err)` as `{}` without `.stack` or `.cause`.
- **Broken async queue trace continuity:** Enqueuing a background job without injecting W3C `traceparent` headers splits every async workflow into orphan spans, making end-to-end latency debugging impossible.
- **Unbounded metric cardinality bombs:** Passing `user_id`, `organization_id`, or raw request URLs (`/v1/orders/91f4a2...`) as Prometheus/OTel metric attributes creates millions of active time series, crashing collectors and multiplying observability bills 50x.
- **Noisy cause-based alerting:** Paging on-call engineers whenever CPU hits 75% for 1 minute instead of alerting on multi-window user-facing **SLO error-budget burn rates**.

## Production Patterns

### 1. PII-Redacted Structured JSON Logger Auto-Injected with OTel `trace_id`
Every JSON log record automatically carries the active OpenTelemetry `trace_id` and `span_id` so clicking any error log jumps straight to its distributed waterfall trace—while sensitive headers and credential paths are redacted before serialization.

```ts
// src/observability/logger.ts
import pino from 'pino';
import { trace, context } from '@opentelemetry/api';

export const logger = pino({
  level: process.env.LOG_LEVEL ?? 'info',
  base: {
    service: process.env.OTEL_SERVICE_NAME ?? 'acme-api',
    version: process.env.APP_VERSION ?? 'dev',
  },
  redact: {
    paths: [
      'req.headers.authorization',
      'req.headers.cookie',
      'req.headers["x-api-key"]',
      '*.password',
      '*.passwordHash',
      '*.secret',
      '*.accessToken',
      '*.refreshToken',
      '*.ssn',
      '*.cardNumber',
    ],
    censor: '[REDACTED]',
  },
  serializers: {
    err: pino.stdSerializers.err,
  },
  mixin() {
    const activeSpan = trace.getSpan(context.active());
    if (!activeSpan) return {};
    const { traceId, spanId, traceFlags } = activeSpan.spanContext();
    return { trace_id: traceId, span_id: spanId, trace_flags: traceFlags };
  },
});
```

### 2. W3C `traceparent` Context Propagation Across Queue Boundaries + Bounded RED Metrics
Propagate trace context explicitly into queue job metadata, record exceptions + `SpanStatusCode.ERROR` before always calling `span.end()` in `finally`, and normalize metric attributes strictly to finite route templates (`http.route`).

```ts
// src/observability/queue-tracing.ts
import {
  context,
  metrics,
  propagation,
  ROOT_CONTEXT,
  SpanKind,
  SpanStatusCode,
  trace,
} from '@opentelemetry/api';
import { logger } from './logger';

const tracer = trace.getTracer('acme.jobs', '1.0.0');
const meter = metrics.getMeter('acme.jobs', '1.0.0');

// LOW-CARDINALITY ONLY: queueName & outcome have < 20 distinct values combined
const jobDurationSeconds = meter.createHistogram('queue.job.duration', {
  description: 'Background job processing latency in seconds',
  unit: 's',
  advice: { explicitBucketBoundaries: [0.01, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5, 10, 30] },
});

export interface TracedJobEnvelope<TPayload> {
  jobId: string;
  queueName: 'invoice.pdf' | 'webhook.deliver' | 'email.transactional';
  carrier: Record<string, string>;
  payload: TPayload;
}

export function buildTracedJob<TPayload>(
  queueName: TracedJobEnvelope<TPayload>['queueName'],
  jobId: string,
  payload: TPayload,
): TracedJobEnvelope<TPayload> {
  const carrier: Record<string, string> = {};
  propagation.inject(context.active(), carrier); // Injects W3C traceparent + tracestate
  return { jobId, queueName, carrier, payload };
}

export async function runTracedJobConsumer<TPayload>(
  envelope: TracedJobEnvelope<TPayload>,
  handler: (payload: TPayload) => Promise<void>,
): Promise<void> {
  const parentCtx = propagation.extract(ROOT_CONTEXT, envelope.carrier);
  const startedAt = performance.now();
  let outcome: 'success' | 'error' = 'success';

  await tracer.startActiveSpan(
    `process ${envelope.queueName}`,
    {
      kind: SpanKind.CONSUMER,
      // High-cardinality IDs belong on SPANS and LOGS, NEVER on metric labels!
      attributes: {
        'messaging.system': 'bullmq',
        'messaging.destination.name': envelope.queueName,
        'messaging.message.id': envelope.jobId,
      },
    },
    parentCtx,
    async (span) => {
      try {
        await handler(envelope.payload);
        span.setStatus({ code: SpanStatusCode.OK });
      } catch (err) {
        outcome = 'error';
        span.recordException(err instanceof Error ? err : new Error(String(err)));
        span.setStatus({ code: SpanStatusCode.ERROR, message: 'job_execution_failed' });
        logger.error({ err, jobId: envelope.jobId, queueName: envelope.queueName }, 'job_failed');
        throw err;
      } finally {
        const elapsedSec = (performance.now() - startedAt) / 1000;
        jobDurationSeconds.record(elapsedSec, {
          'messaging.destination.name': envelope.queueName,
          'job.outcome': outcome,
        });
        span.end();
      }
    },
  );
}
```

### 3. RED Metrics & Multi-Window SLO Burn-Rate Alerting
Track **R**ate, **E**rrors, and **D**uration on every ingress boundary using normalized route templates (`/v1/orders/:id`), and page humans only when error budgets burn across **both** short and long windows (e.g., `14.4x` burn rate over `1h` AND `5m` = 2% of 30-day 99.9% SLO budget consumed in 1 hour), cutting false-positive pages from transient 10-second blips.

## Hard Rules (NEVER)
- **NEVER put unbounded or high-cardinality values into metric attributes/labels** (`user_id`, `tenant_id`, `email`, `request_id`, `ip_address`, raw `url.pathname` with UUIDs, or raw error message strings). Keep every metric's total label-combination product `< 500`; store high-cardinality IDs exclusively on **trace spans** and **structured JSON logs**.
- **NEVER log raw `Authorization` headers, cookies, session tokens, API keys, passwords, full credit card numbers, or raw request bodies on auth/billing routes.** Configure centralized logger field redaction.
- **NEVER use `console.log` / `print` in production application modules** once the structured logger is initialized, and never format variable values via string concatenation instead of structured JSON key-value fields (`logger.info({ orderId, cents }, 'order_created')`).
- **NEVER start a manual OpenTelemetry span without guaranteeing `span.end()` inside a `finally` block** and flushing `sdk.shutdown()` on `SIGTERM` so final crash spans reach the OTLP collector.
- **NEVER enable 100% head-based trace sampling on high-RPS health-check endpoints (`/healthz`, `/metrics`).** Drop health probes at ingress/sampler config and apply tail sampling (100% of errors + slow `>p99` traces, 5–10% of healthy baseline traffic).

## Verification Gate
1. Trigger one HTTP request that enqueues an async worker job and confirm both the HTTP server span and worker consumer span share the **exact same 32-hex-char `trace_id`** and appear in every emitted JSON log line.
2. Send a request containing an `Authorization: Bearer secret-test-value` header and a thrown `Error` and verify logs emit `"[REDACTED]"` for the header while preserving the full `err.stack`.
3. Inspect exported `/metrics` or OTLP metric attributes to confirm `http.route` contains parameterized templates (`/v1/users/:id`) and zero UUIDs or user identifiers appear in metric labels.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
