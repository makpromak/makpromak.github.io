---
name: "oauth2-passkeys-session-auth"
description: "Implement production WebAuthn Passkeys, OAuth 2.1 PKCE flows, opaque HttpOnly database/Redis sessions, refresh-token family rotation, and Origin CSRF checks with Better Auth or Auth.js. Use when building login, sessions, or token refresh."
version: "1.0.0"
category: "06-security-auth-payments"
tags: ["authentication", "oauth2", "pkce", "passkeys", "webauthn", "sessions", "csrf"]
globs: ["**/auth/**/*.ts", "**/api/auth/**/*.ts", "**/middleware.ts", "**/session*.ts"]
---

# OAuth 2.1 PKCE, WebAuthn Passkeys & Hardened Session Auth

## When to Activate
- Implementing user authentication with Better Auth, Auth.js, Lucia-style custom sessions, OAuth 2.1 providers, or WebAuthn Passkeys (`@simplewebauthn/server`).
- Designing session cookie attributes, sliding session renewals, or mobile/SPA refresh-token rotation.
- Auditing login flows against authorization-code interception, CSRF login fixation, XSS token theft, or replay attacks.

## Why Default LLM Output Fails
- **Storing JWTs in `localStorage`:** Default tutorials persist raw `access_token` and `refresh_token` strings in `localStorage`, handing instant full-account takeover to any XSS gadget or compromised third-party script.
- **OAuth without `S256` PKCE + cookie-bound `state`:** Omitting `code_verifier` / `code_challenge` or failing to bind `state` to the caller's browser cookie enables login CSRF and authorization-code injection.
- **Unhashed session tokens in the database:** Storing plaintext session IDs in `sessions.token` turns a read-only SQL injection or database backup leak into immediate impersonation of every active user; store `SHA-256(rawToken)` instead.
- **Static refresh tokens without reuse revocation:** Issuing non-rotating refresh tokens—or rotating without tracking `family_id`—lets a stolen refresh token mint new access tokens indefinitely alongside the legitimate user.

## Production Patterns

### 1. Opaque `SHA-256` Hashed Sessions in `__Host-` `HttpOnly` Cookies + Strict `Origin` CSRF Guard
Generate `256` bits of cryptographic entropy, store only the SHA-256 digest in Postgres/Redis, set `__Host-session` with `HttpOnly; Secure; SameSite=Lax; Path=/`, and enforce `Origin` header matching on all state-changing requests.

```typescript
import { createHash, randomBytes, timingSafeEqual } from "node:crypto";

const SESSION_COOKIE = "__Host-app_session";
const SESSION_TTL_MS = 1000 * 60 * 60 * 24 * 14; // 14 days

export function generateOpaqueToken(): { rawToken: string; tokenHash: string } {
  const rawToken = randomBytes(32).toString("base64url");
  const tokenHash = createHash("sha256").update(rawToken, "utf8").digest("hex");
  return { rawToken, tokenHash };
}

export function serializeSessionCookie(rawToken: string, expiresAt: Date): string {
  return [
    `${SESSION_COOKIE}=${rawToken}`,
    "Path=/",
    "HttpOnly",
    "Secure",
    "SameSite=Lax",
    `Expires=${expiresAt.toUTCString()}`,
  ].join("; ");
}

export function assertValidCsrfOrigin(req: Request, allowedOrigins: ReadonlySet<string>): void {
  if (req.method === "GET" || req.method === "HEAD" || req.method === "OPTIONS") return;
  const origin = req.headers.get("origin");
  if (!origin || !allowedOrigins.has(origin)) {
    throw new Response("Forbidden: Cross-origin state mutation blocked", { status: 403 });
  }
}

export function verifyOAuthState(cookieState: string | null, queryState: string | null): boolean {
  if (!cookieState || !queryState) return false;
  const a = Buffer.from(cookieState, "utf8");
  const b = Buffer.from(queryState, "utf8");
  return a.length === b.length && timingSafeEqual(a, b);
}

export function createPkcePair(): { codeVerifier: string; codeChallenge: string } {
  const codeVerifier = randomBytes(32).toString("base64url");
  const codeChallenge = createHash("sha256").update(codeVerifier).digest("base64url");
  return { codeVerifier, codeChallenge };
}
```

### 2. Refresh-Token Family Rotation with Automatic Reuse Revocation
Track every refresh token inside a `family_id`. When a token is exchanged, mark it `consumed_at` atomically. If a previously consumed token is ever presented again, revoke the entire `family_id` immediately.

```typescript
export interface RefreshTokenRecord {
  id: string;
  userId: string;
  familyId: string;
  tokenHash: string;
  consumedAt: Date | null;
  revokedAt: Date | null;
  expiresAt: Date;
}

export async function rotateRefreshToken(
  rawPresentedToken: string,
  store: {
    findByHash: (hash: string) => Promise<RefreshTokenRecord | null>;
    consumeAndInsertChild: (parentId: string, child: { familyId: string; userId: string; tokenHash: string; expiresAt: Date }) => Promise<boolean>;
    revokeEntireFamily: (familyId: string) => Promise<void>;
  }
): Promise<{ newRawRefreshToken: string; userId: string }> {
  const presentedHash = createHash("sha256").update(rawPresentedToken, "utf8").digest("hex");
  const record = await store.findByHash(presentedHash);

  if (!record || record.revokedAt || record.expiresAt <= new Date()) {
    throw new Response("Invalid or expired refresh token", { status: 401 });
  }

  // REUSE DETECTED: Both attacker and victim hold tokens from the same lineage -> nuke family!
  if (record.consumedAt !== null) {
    await store.revokeEntireFamily(record.familyId);
    throw new Response("Compromised token family revoked", { status: 401 });
  }

  const { rawToken, tokenHash } = generateOpaqueToken();
  const expiresAt = new Date(Date.now() + SESSION_TTL_MS);
  const rotated = await store.consumeAndInsertChild(record.id, {
    familyId: record.familyId,
    userId: record.userId,
    tokenHash,
    expiresAt,
  });

  if (!rotated) {
    await store.revokeEntireFamily(record.familyId);
    throw new Response("Concurrent refresh replay detected", { status: 401 });
  }

  return { newRawRefreshToken: rawToken, userId: record.userId };
}
```

## Hard Rules (NEVER)
1. **NEVER** store session tokens, OAuth access tokens, or refresh tokens in `localStorage` or `sessionStorage`; use `HttpOnly; Secure; SameSite=Lax` cookies (prefer the `__Host-` cookie prefix).
2. **NEVER** launch an OAuth 2.0/2.1 authorization redirect without generating both a random cookie-bound `state` and an `S256` PKCE `code_verifier`/`code_challenge` pair.
3. **NEVER** store raw unhashed session tokens, refresh tokens, magic-link tokens, or password-reset tokens in the database; always store their `SHA-256` hash.
4. **NEVER** accept WebAuthn Passkey assertions without verifying single-use server-stored `challenge`, exact `expectedOrigin`, exact `expectedRPID`, `requireUserVerification: true`, and updated authenticator `counter`.
5. **NEVER** allow cookie-authenticated `POST`/`PUT`/`PATCH`/`DELETE` routes without strict `Origin` header validation.
6. **NEVER** preserve the pre-login session ID after authentication or privilege elevation; always rotate the session token to defeat session fixation.

## Verification Gate
- Inspect `Set-Cookie` headers in integration tests: confirm `__Host-` prefix, `HttpOnly`, `Secure`, `SameSite=Lax`, `Path=/`, and zero `Domain=` attribute.
- Replay an already-used refresh token in an automated test and assert the newly minted child token in the same `familyId` immediately stops working (`401`).
- Test OAuth callback with mismatched `state` and missing `code_verifier`, asserting immediate `400`/`401` rejection without token exchange.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
