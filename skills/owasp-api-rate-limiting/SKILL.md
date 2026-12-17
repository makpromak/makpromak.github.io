---
name: "owasp-api-rate-limiting"
description: "Harden public HTTP APIs against abuse, SSRF, DNS rebinding, mass assignment, and permissive CORS. Use when adding Redis sliding-window rate limits, fetching user-supplied URLs, validating DTOs, or setting CSP nonces."
version: "1.0.0"
category: "06-security-auth-payments"
tags: ["owasp", "rate-limiting", "ssrf", "api-security", "cors", "csp", "redis"]
globs: ["**/api/**/*.ts", "**/middleware.ts", "**/security/**/*.ts", "**/routes/**/*.py"]
---

# OWASP API Hardening, Rate Limiting & SSRF Defense

## When to Activate
- Exposing public REST, GraphQL, webhook-test, AI inference, login, OTP, or password-reset endpoints.
- Fetching user-supplied URLs (webhook callbacks, OpenGraph link previews, PDF/image imports, MCP/remote connectors).
- Configuring CORS headers, Content-Security-Policy (CSP) nonces, and inbound DTO field allowlists.

## Why Default LLM Output Fails
- **In-memory `Map` rate limiters & spoofable `X-Forwarded-For`:** In-memory counters reset across serverless instances and container replicas, while blindly reading the leftmost `X-Forwarded-For` entry allows attackers to rotate fake IPs on every request.
- **Naive string-regex SSRF checks (DNS rebinding bypass):** Checking `!url.hostname.startsWith("127.")` fails against `http://169.254.169.254` (cloud metadata), IPv6 `::ffff:169.254.169.254`, decimal/octal IPs, `302` redirects to internal hosts, and DNS rebinding where `evil.example` resolves to a public IP during validation and `169.254.169.254` during `fetch()`.
- **Mass assignment (`Object.assign` / spread into ORM):** Passing `await req.json()` directly into `db.update(users).set(body)` allows callers to inject `role: "admin"`, `plan: "enterprise"`, or `credits: 999999` (OWASP API3).
- **Reflected CORS credentials:** Echoing `Access-Control-Allow-Origin: req.headers.get("origin")` alongside `Access-Control-Allow-Credentials: true` hands cross-site read/write access to every domain on the internet.

## Production Patterns

### 1. Atomic Redis Lua Sliding-Window Rate Limiter (Emitting Standard `Retry-After` Headers)
Key authenticated traffic by `user:{id}` or `tenant:{id}` (with tighter per-endpoint tiers for auth/LLM routes) and unauthenticated traffic by verified proxy IP (or `/64` IPv6 prefix so attackers cannot rotate through `2^64` host addresses).

```typescript
import type IORedis from "ioredis";

const SLIDING_WINDOW_LUA = `
local key = KEYS[1]
local now = tonumber(ARGV[1])
local windowMs = tonumber(ARGV[2])
local maxReq = tonumber(ARGV[3])
local member = ARGV[4]

redis.call("ZREMRANGEBYSCORE", key, 0, now - windowMs)
local current = redis.call("ZCARD", key)
if current >= maxReq then
  local oldest = redis.call("ZRANGE", key, 0, 0, "WITHSCORES")
  local retryMs = windowMs - (now - tonumber(oldest[2] or now))
  return {0, 0, math.max(retryMs, 100)}
end
redis.call("ZADD", key, now, member)
redis.call("PEXPIRE", key, windowMs)
return {1, maxReq - current - 1, windowMs}
`;

export async function enforceRateLimit(
  redis: IORedis,
  opts: { bucket: string; subjectKey: string; windowMs: number; maxRequests: number }
): Promise<{ allowed: boolean; headers: Record<string, string> }> {
  const now = Date.now();
  const member = `${now}-${Math.random().toString(36).slice(2, 10)}`;
  const [allowedNum, remaining, resetMs] = (await redis.eval(
    SLIDING_WINDOW_LUA,
    1,
    `rl:${opts.bucket}:${opts.subjectKey}`,
    now,
    opts.windowMs,
    opts.maxRequests,
    member
  )) as [number, number, number];

  const resetSec = Math.ceil(resetMs / 1000);
  const headers: Record<string, string> = {
    "RateLimit-Limit": String(opts.maxRequests),
    "RateLimit-Remaining": String(remaining),
    "RateLimit-Reset": String(resetSec),
  };
  if (allowedNum === 0) headers["Retry-After"] = String(resetSec);
  return { allowed: allowedNum === 1, headers };
}
```

### 2. DNS-Rebinding-Safe Outbound URL Fetcher (Single-Resolution IP Pinning)
Resolve DNS **once**, block every private/loopback/link-local IPv4 and IPv6 CIDR (including AWS/GCP/Azure `169.254.169.254` metadata and IPv4-mapped IPv6 `::ffff:`), pin the socket connection to that exact validated IP via Undici `Agent` `connect.lookup`, and forbid automatic redirects.

```typescript
import dns from "node:dns/promises";
import net from "node:net";
import { Agent, fetch as undiciFetch } from "undici";

function isPrivateOrReservedIp(ip: string): boolean {
  const normalized = ip.toLowerCase().startsWith("::ffff:") ? ip.slice(7) : ip;
  if (net.isIPv4(normalized)) {
    const [a, b] = normalized.split(".").map(Number);
    return (
      a === 0 ||
      a === 10 ||
      a === 127 ||
      (a === 100 && b >= 64 && b <= 127) || // CGNAT / Tailscale
      (a === 169 && b === 254) || // Cloud IMDS link-local 169.254.169.254
      (a === 172 && b >= 16 && b <= 31) ||
      (a === 192 && b === 168) ||
      a >= 224
    );
  }
  if (net.isIPv6(normalized)) {
    const lower = normalized.toLowerCase();
    return (
      lower === "::" ||
      lower === "::1" ||
      lower.startsWith("fe8") ||
      lower.startsWith("fe9") ||
      lower.startsWith("fea") ||
      lower.startsWith("feb") ||
      lower.startsWith("fc") ||
      lower.startsWith("fd")
    );
  }
  return true;
}

export async function safeExternalFetch(rawUrl: string): Promise<Response> {
  const parsed = new URL(rawUrl);
  if (parsed.protocol !== "https:" || parsed.username || parsed.password) {
    throw new Error("Only unauthenticated HTTPS URLs are permitted");
  }
  const records = await dns.lookup(parsed.hostname, { all: true, verbatim: true });
  if (records.length === 0 || records.some((r) => isPrivateOrReservedIp(r.address))) {
    throw new Error("Blocked private, loopback, or metadata IP target");
  }

  // Pin resolved IP inside custom dispatcher so DNS cannot rebind on connect!
  const pinned = records[0];
  const dispatcher = new Agent({
    connect: {
      timeout: 3000,
      lookup: (_host, _opts, cb) => cb(null, [{ address: pinned.address, family: pinned.family }]),
    },
  });

  try {
    const res = await undiciFetch(parsed.toString(), {
      method: "GET",
      redirect: "error", // Never auto-follow 30x redirects into internal networks
      signal: AbortSignal.timeout(5000),
      dispatcher,
    });
    return res as unknown as Response;
  } finally {
    await dispatcher.close();
  }
}
```

## Hard Rules (NEVER)
1. **NEVER** perform server-side `fetch()` on a user-supplied URL without resolving DNS once, rejecting all RFC1918 / loopback / `169.254.0.0/16` / IPv6 ULA & link-local ranges, pinning the resolved IP, and disabling automatic `3xx` redirects.
2. **NEVER** ship authentication, OTP, password-reset, payment, or LLM generation endpoints without distributed Redis/edge rate limiting returning `429` + `Retry-After`.
3. **NEVER** spread raw request JSON directly into database `INSERT`/`UPDATE` statements; parse through strict allowlist schemas (`z.object({...}).strict()`).
4. **NEVER** reflect arbitrary `Origin` headers into `Access-Control-Allow-Origin` or pair `*` with `Access-Control-Allow-Credentials: true`; match against an exact `Set<string>` of trusted origins and add `Vary: Origin`.
5. **NEVER** trust raw `X-Forwarded-For` unless stripped/appended by a known edge proxy (`CF-Connecting-IP`, Vercel `x-forwarded-for`, or explicit `trustedProxyDepth`); normalize IPv6 clients to their `/64` prefix for rate-limit keys.

## Verification Gate
- Test `safeExternalFetch` against `https://127.0.0.1`, `https://169.254.169.254/latest/meta-data/`, `https://[::ffff:169.254.169.254]`, and a `302` redirect to `http://localhost:8080`; assert every case throws before opening a socket.
- Burst `maxRequests + 5` concurrent calls against rate-limited routes and assert `429` responses include `Retry-After` and `RateLimit-Remaining: 0`.
- Send undeclared `{ "role": "admin", "isVerified": true }` fields to user profile `PATCH` endpoints and confirm `400`/`422` rejection.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
