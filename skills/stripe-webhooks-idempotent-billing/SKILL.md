---
name: "stripe-webhooks-idempotent-billing"
description: "Build bulletproof Stripe Checkout, Subscriptions, and webhook consumers with raw-body signature verification, atomic event_id deduplication, out-of-order state reconciliation, and server-side price entitlements."
version: "1.0.0"
category: "06-security-auth-payments"
tags: ["stripe", "webhooks", "billing", "subscriptions", "idempotency", "payments", "saas"]
globs: ["**/webhooks/stripe/**/*.ts", "**/billing/**/*.ts", "**/stripe/**/*.ts", "**/payments/**/*.py"]
---

# Stripe Webhooks & Idempotent Subscription Billing

## When to Activate
- Implementing Stripe Checkout, Customer Portal, Subscriptions, usage-based meters, or one-time payment flows.
- Writing `/api/webhooks/stripe` ingestion routes in Next.js App Router, Express, Fastify, Hono, or FastAPI.
- Fixing webhook `No signatures found matching the expected signature` bugs, duplicate entitlement grants, or out-of-order subscription race conditions.

## Why Default LLM Output Fails
- **Parsing JSON before signature verification:** Calling `await req.json()` and re-serializing `JSON.stringify(body)` alters key whitespace and breaks `stripe.webhooks.constructEvent()`, causing 100% signature failure—or worse, tempting developers to skip signature checks.
- **No `event.id` deduplication table:** Stripe retries webhook deliveries for up to 72 hours on timeouts or network blips. Without an atomic `processed_stripe_events(event_id PRIMARY KEY)` insert, retries double-credit tokens, send duplicate welcome emails, or corrupt ledgers.
- **Assuming webhooks arrive in chronological order:** `customer.subscription.updated` or `invoice.paid` routinely arrives **before** `checkout.session.completed`, and delayed retries can deliver an older `past_due` snapshot after a newer `active` event.
- **Trusting client-supplied prices or creating duplicate customers:** Accepting `priceId` or `amount` directly from browser requests—or letting Checkout auto-create orphan Stripe Customers instead of binding one canonical `stripe_customer_id` per workspace—breaks billing integrity.

## Production Patterns

### 1. Raw-Bytes Signature Verification, Atomic `event.id` Deduplication & Canonical State Sync
Read untouched `await req.text()` bytes, claim `event.id` atomically via `ON CONFLICT DO NOTHING`, and reconcile subscriptions by fetching the authoritative latest subscription snapshot directly from Stripe (`stripe.subscriptions.retrieve`) rather than trusting potentially out-of-order event snapshots.

```typescript
import Stripe from "stripe";

const stripe = new Stripe(process.env.STRIPE_SECRET_KEY!, { apiVersion: "2025-02-24.acacia" });

// Prerequisite DDL: CREATE TABLE processed_stripe_events (event_id text PRIMARY KEY, event_type text NOT NULL, processed_at timestamptz NOT NULL DEFAULT now());

export async function handleStripeWebhook(
  req: Request,
  repo: {
    tryClaimEvent: (eventId: string, eventType: string) => Promise<boolean>;
    unclaimFailedEvent: (eventId: string) => Promise<void>;
    upsertWorkspaceSubscription: (data: {
      stripeCustomerId: string;
      subscriptionId: string;
      status: Stripe.Subscription.Status;
      priceId: string;
      currentPeriodEnd: Date;
      cancelAtPeriodEnd: boolean;
    }) => Promise<void>;
  }
): Promise<Response> {
  const signature = req.headers.get("stripe-signature");
  if (!signature) return new Response("Missing stripe-signature header", { status: 400 });

  // CRITICAL: Must pass untouched raw request body text/Buffer, never parsed JSON
  const rawBody = await req.text();
  let event: Stripe.Event;
  try {
    event = stripe.webhooks.constructEvent(rawBody, signature, process.env.STRIPE_WEBHOOK_SECRET!);
  } catch {
    return new Response("Webhook signature verification failed", { status: 400 });
  }

  // Atomic idempotency gate: INSERT ... ON CONFLICT (event_id) DO NOTHING
  const isFirstDelivery = await repo.tryClaimEvent(event.id, event.type);
  if (!isFirstDelivery) {
    return Response.json({ received: true, deduplicated: true }, { status: 200 });
  }

  try {
    const subId = extractSubscriptionId(event);
    if (subId) {
      // Defeat out-of-order webhook races by pulling canonical live state from Stripe
      const liveSub = await stripe.subscriptions.retrieve(subId);
      const customerId = typeof liveSub.customer === "string" ? liveSub.customer : liveSub.customer.id;
      const primaryItem = liveSub.items.data[0];

      await repo.upsertWorkspaceSubscription({
        stripeCustomerId: customerId,
        subscriptionId: liveSub.id,
        status: liveSub.status,
        priceId: primaryItem?.price.id ?? "unknown",
        currentPeriodEnd: new Date(liveSub.current_period_end * 1000),
        cancelAtPeriodEnd: liveSub.cancel_at_period_end,
      });
    }
    return Response.json({ received: true }, { status: 200 });
  } catch (err) {
    // Release claim on transient failure so Stripe's exponential retry re-processes cleanly
    await repo.unclaimFailedEvent(event.id);
    console.error(JSON.stringify({ event: "stripe_webhook_failed", eventId: event.id, type: event.type }));
    return new Response("Transient processing error", { status: 500 });
  }
}

function extractSubscriptionId(event: Stripe.Event): string | null {
  switch (event.type) {
    case "checkout.session.completed": {
      const session = event.data.object as Stripe.Checkout.Session;
      return typeof session.subscription === "string" ? session.subscription : session.subscription?.id ?? null;
    }
    case "customer.subscription.created":
    case "customer.subscription.updated":
    case "customer.subscription.deleted":
      return (event.data.object as Stripe.Subscription).id;
    case "invoice.paid":
    case "invoice.payment_failed": {
      const inv = event.data.object as Stripe.Invoice;
      return typeof inv.subscription === "string" ? inv.subscription : inv.subscription?.id ?? null;
    }
    default:
      return null;
  }
}
```

### 2. Server-Side Plan Mapping & Pre-Bound `stripe_customer_id` Checkout Creation
Resolve plan names (`"pro_monthly"`, `"team_annual"`) against a strict server allowlist and bind one persistent `stripe_customer_id` per tenant before creating a Checkout Session.

```typescript
const SERVER_PLAN_TO_PRICE_ID: Record<"pro_monthly" | "team_annual", string> = {
  pro_monthly: process.env.STRIPE_PRICE_PRO_MONTHLY!,
  team_annual: process.env.STRIPE_PRICE_TEAM_ANNUAL!,
};

export async function createTenantCheckoutSession(params: {
  workspaceId: string;
  ownerEmail: string;
  existingStripeCustomerId: string | null;
  planKey: "pro_monthly" | "team_annual";
  saveCustomerId: (workspaceId: string, customerId: string) => Promise<void>;
}) {
  const priceId = SERVER_PLAN_TO_PRICE_ID[params.planKey];
  if (!priceId) throw new Error("Unsupported billing plan");

  let customerId = params.existingStripeCustomerId;
  if (!customerId) {
    const customer = await stripe.customers.create(
      { email: params.ownerEmail, metadata: { workspaceId: params.workspaceId } },
      { idempotencyKey: `create-customer:${params.workspaceId}` }
    );
    customerId = customer.id;
    await params.saveCustomerId(params.workspaceId, customerId);
  }

  return stripe.checkout.sessions.create({
    customer: customerId,
    mode: "subscription",
    line_items: [{ price: priceId, quantity: 1 }],
    client_reference_id: params.workspaceId,
    subscription_data: { metadata: { workspaceId: params.workspaceId } },
    success_url: `${process.env.APP_BASE_URL}/settings/billing?checkout=success`,
    cancel_url: `${process.env.APP_BASE_URL}/settings/billing?checkout=canceled`,
  });
}
```

## Hard Rules (NEVER)
1. **NEVER** parse JSON body middleware ahead of `stripe.webhooks.constructEvent`; always verify `stripe-signature` against untouched raw bytes.
2. **NEVER** process a Stripe webhook without recording `event.id` in a persistent unique table (`ON CONFLICT DO NOTHING`) to guarantee idempotency across retries.
3. **NEVER** provision paid entitlements solely from the client-side `success_url` redirect without server-verified Stripe session/webhook state.
4. **NEVER** accept arbitrary `amount`, `currency`, or unvalidated `priceId` values from browser requests; map semantic plan keys to server-configured Stripe Price IDs.
5. **NEVER** omit `customer: customerId` when launching Checkout for an authenticated workspace; pre-create and persist one `stripe_customer_id` per workspace to prevent split billing records.

## Verification Gate
- Replay the exact same signed `checkout.session.completed` payload twice using `stripe trigger` or `stripe.webhooks.generateTestHeaderString`; verify the first returns `200` and updates the DB, and the second returns `200 { "deduplicated": true }` with zero duplicate writes.
- Deliver `customer.subscription.updated` (`status: "canceled"`) followed by a delayed `customer.subscription.created` (`status: "active"`) in a test against a mocked `stripe.subscriptions.retrieve` returning `"canceled"`; confirm final DB status remains `"canceled"`.
- Confirm unsigned or tampered webhook bodies return `400` immediately before touching the database.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
