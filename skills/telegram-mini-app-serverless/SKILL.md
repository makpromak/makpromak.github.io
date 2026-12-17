---
name: "telegram-mini-app-serverless"
description: "Build secure Telegram Mini Apps and idempotent serverless bots with server-side WebAppData HMAC-SHA256 initData validation, auth_date freshness, update_id deduplication, sub-2s ACKs, and Stars ledgers."
version: "1.0.0"
category: "02-rag-voice-telegram"
tags: ["telegram-mini-app", "tma", "telegram-bot", "serverless-webhooks", "hmac-sha256", "telegram-stars"]
globs: ["**/telegram/**/*.ts", "**/tma/**/*.tsx", "**/tma/**/*.ts", "**/bot/**/*.ts", "**/bot/**/*.py"]
---

# Telegram Mini Apps & Idempotent Serverless Bots

## When to Activate
Activate this skill when building Telegram Mini Apps (TMA / WebApps), serverless Telegram Bot webhook handlers (Next.js Route Handlers, Cloudflare Workers, FastAPI), `initData` authentication middleware, or Telegram Stars (`XTR`) digital payment flows.

## Why Default LLM Output Fails
- **Forged `initDataUnsafe` auth bypass:** Default tutorials send `window.Telegram.WebApp.initDataUnsafe.user.id` in JSON POST bodies and trust it on the server, allowing anyone with `curl` to impersonate any Telegram user ID.
- **Reversed HMAC key derivation:** LLMs frequently swap the key and message in Telegram's two-step WebApp signature spec (`HMAC_SHA256(key="WebAppData", msg=BOT_TOKEN)` — `"WebAppData"` is the **key**, not the message!), use non-constant-time `===` string comparison, or skip `auth_date` freshness checks (enabling infinite replay of leaked tokens).
- **Webhook retry storms (`> 2s` synchronous LLM work):** Running slow LLM completions synchronously inside a Telegram webhook delays the HTTP `200` ACK, triggering Telegram's retry loop and sending duplicate bot messages or double-crediting purchases.
- **Broken iOS/Android fullscreen safe areas:** Hardcoding `100vh` instead of `--tg-viewport-stable-height` and ignoring `--tg-safe-area-inset-*` + `--tg-content-safe-area-inset-top` clips headers behind the Telegram close pill and dynamic island.

## Production Patterns

### 1. Constant-Time `initData` `WebAppData` HMAC-SHA256 & Replay-Window Validator
```typescript
import crypto from "node:crypto";

export interface VerifiedTelegramUser {
  id: number;
  first_name: string;
  username?: string;
  language_code?: string;
  is_premium?: boolean;
}

export function verifyTelegramWebAppInitData(
  rawInitData: string,
  botToken: string,
  maxAgeSeconds = 3600,
  nowUnixSeconds = Math.floor(Date.now() / 1000),
): { user: VerifiedTelegramUser; authDate: number; queryId: string | null } {
  if (!rawInitData || !botToken) throw new Error("Missing rawInitData or botToken.");
  const params = new URLSearchParams(rawInitData);
  const receivedHash = params.get("hash");
  if (!receivedHash || !/^[0-9a-f]{64}$/i.test(receivedHash)) throw new Error("Missing or malformed initData hash.");

  const authDate = Number(params.get("auth_date"));
  if (!Number.isInteger(authDate) || authDate <= 0) throw new Error("Invalid auth_date in initData.");
  if (nowUnixSeconds - authDate > maxAgeSeconds || authDate - nowUnixSeconds > 60) {
    throw new Error("Expired or clock-skewed initData auth_date.");
  }

  // Build alphabetically sorted key=value lines excluding ONLY "hash" (keep "signature" for Ed25519 compat).
  const dataCheckString = [...params.entries()]
    .filter(([k]) => k !== "hash")
    .sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0))
    .map(([k, v]) => `${k}=${v}`)
    .join("\n");

  // CRITICAL SPEC ORDER: HMAC-SHA256 with key = "WebAppData" and message = botToken!
  const secretKey = crypto.createHmac("sha256", "WebAppData").update(botToken).digest();
  const computedHash = crypto.createHmac("sha256", secretKey).update(dataCheckString).digest();
  const receivedBuf = Buffer.from(receivedHash, "hex");

  if (computedHash.length !== receivedBuf.length || !crypto.timingSafeEqual(computedHash, receivedBuf)) {
    throw new Error("Telegram initData HMAC signature mismatch.");
  }

  const rawUser = params.get("user");
  if (!rawUser) throw new Error("Verified initData contains no user object.");
  const user = JSON.parse(rawUser) as VerifiedTelegramUser;
  if (typeof user.id !== "number") throw new Error("Malformed Telegram user.id.");

  return { user, authDate, queryId: params.get("query_id") };
}
```

### 2. Sub-2s Idempotent Webhook Handler (`update_id` Dedup + Telegram Stars `XTR` Ledger)
Verify `X-Telegram-Bot-Api-Secret-Token` in constant time, deduplicate `update_id` atomically before executing side effects, answer `pre_checkout_query` within `< 10s`, record `telegram_payment_charge_id` idempotently, and offload slow AI work via edge `waitUntil` or a durable queue.

```typescript
import crypto from "node:crypto";

export interface BotPersistence {
  /** Atomic INSERT ... ON CONFLICT (update_id) DO NOTHING RETURNING true (or SET NX EX 86400). */
  claimUpdateIdOnce(updateId: number): Promise<boolean>;
  /** Atomic unique ledger insert on telegram_payment_charge_id before granting Stars entitlement. */
  grantStarsPurchaseOnce(chargeId: string, userId: number, payload: string, starsAmount: number): Promise<void>;
}

export interface ExecutionContextLike {
  waitUntil(promise: Promise<unknown>): void;
}

function verifyWebhookSecretHeader(headerVal: string | null, expectedSecret: string): boolean {
  if (!headerVal || !expectedSecret) return false;
  const a = Buffer.from(headerVal);
  const b = Buffer.from(expectedSecret);
  return a.length === b.length && crypto.timingSafeEqual(a, b);
}

export async function handleTelegramWebhook(
  req: Request,
  env: { TELEGRAM_BOT_TOKEN: string; TELEGRAM_WEBHOOK_SECRET: string },
  store: BotPersistence,
  ctx: ExecutionContextLike,
  runSlowAiReply: (chatId: number, text: string) => Promise<void>,
): Promise<Response> {
  if (!verifyWebhookSecretHeader(req.headers.get("X-Telegram-Bot-Api-Secret-Token"), env.TELEGRAM_WEBHOOK_SECRET)) {
    return new Response("Unauthorized webhook secret", { status: 401 });
  }

  const update = await req.json();
  const claimed = await store.claimUpdateIdOnce(Number(update.update_id));
  if (!claimed) {
    // Duplicate retry from Telegram — ACK 200 immediately without re-running side effects!
    return Response.json({ ok: true, deduplicated: true });
  }

  const tgApi = (method: string, body: unknown) =>
    fetch(`https://api.telegram.org/bot${env.TELEGRAM_BOT_TOKEN}/${method}`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(body),
    });

  // Telegram Stars: pre_checkout_query MUST receive answerPreCheckoutQuery within 10 seconds.
  if (update.pre_checkout_query) {
    await tgApi("answerPreCheckoutQuery", { pre_checkout_query_id: update.pre_checkout_query.id, ok: true });
    return Response.json({ ok: true });
  }

  // Telegram Stars: idempotent fulfillment keyed on telegram_payment_charge_id.
  if (update.message?.successful_payment) {
    const sp = update.message.successful_payment;
    await store.grantStarsPurchaseOnce(
      sp.telegram_payment_charge_id,
      update.message.from.id,
      sp.invoice_payload,
      sp.total_amount,
    );
    return Response.json({ ok: true });
  }

  if (update.message?.text && update.message?.chat?.id) {
    // Dispatch slow LLM generation asynchronously and ACK HTTP 200 in <200ms.
    ctx.waitUntil(runSlowAiReply(update.message.chat.id, update.message.text));
  }

  return Response.json({ ok: true });
}
```

In the Mini App frontend stylesheet, bind layout height and top/bottom clearances to Telegram's runtime CSS variables (`height: var(--tg-viewport-stable-height, 100dvh)` and `padding-top: calc(var(--tg-safe-area-inset-top, 0px) + var(--tg-content-safe-area-inset-top, 0px))`) and call `Telegram.WebApp.ready()` immediately on hydration.

## Hard Rules (NEVER)
1. **NEVER** authenticate Mini App API calls using `initDataUnsafe` fields — always transmit the raw `Telegram.WebApp.initData` query string in an `Authorization: tma <rawInitData>` header and verify HMAC-SHA256 + `auth_date` server-side.
2. **NEVER** compute the WebApp secret key with `botToken` as the HMAC key — the spec strictly requires `HMAC_SHA256(key = "WebAppData", message = botToken)` compared via `crypto.timingSafeEqual`.
3. **NEVER** accept webhook POSTs without validating `X-Telegram-Bot-Api-Secret-Token` (configured via `setWebhook` `secret_token`) and atomically deduplicating `update_id`.
4. **NEVER** block a Telegram webhook HTTP response for `> 2,000ms` on LLM streaming or external I/O, and never credit a Telegram Stars purchase without uniqueness enforcement on `telegram_payment_charge_id`.
5. **NEVER** expose `TELEGRAM_BOT_TOKEN` to client bundles (`NEXT_PUBLIC_*` / `VITE_*`) or hardcode `100vh` without `--tg-viewport-stable-height` and safe-area insets.

## Verification Gate
- Unit-test `verifyTelegramWebAppInitData` against official Telegram test vectors, tampered `user.id` strings, and stale `auth_date` (`now - 7200`), asserting immediate rejection on tampering or expiry.
- Replay the exact same webhook JSON payload (`update_id: 9001`) twice and verify `runSlowAiReply` / `grantStarsPurchaseOnce` executes once while both HTTP calls return `200 OK` in `< 200ms`.
- Confirm missing/wrong `X-Telegram-Bot-Api-Secret-Token` returns `401` before parsing JSON.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
