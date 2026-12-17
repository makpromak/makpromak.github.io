---
name: "typescript-strict-architecture"
description: "Use when designing or refactoring TypeScript 5.7+ codebases. Enforces noUncheckedIndexedAccess, exactOptionalPropertyTypes, verbatimModuleSyntax, exhaustive discriminated unions, zero-cost branded IDs, satisfies configs, and unknown boundary parsing."
version: "1.0.0"
category: "10-architecture-dx-oss"
tags: ["typescript", "strict-typing", "branded-types", "discriminated-unions", "type-safety", "architecture"]
globs: ["**/*.ts", "**/*.tsx", "**/tsconfig*.json"]
---

# Strict TypeScript 5.7+ System Architecture

## When to Activate
Activate this skill when scaffolding `tsconfig.json`, modeling domain entities and state machines, typing API/database boundaries, or eliminating runtime `TypeError: Cannot read properties of undefined` bugs in TypeScript 5.7+ applications and libraries.

## Why Default LLM Output Fails
1. **Incomplete `"strict": true` leaves array/record holes open:** `"strict": true` alone still types `items[99]` and `dict[arbitraryKey]` as `T` rather than `T | undefined`, causing production crashes on empty arrays and missing dictionary lookups.
2. **Bag-of-optionals permits impossible states:** Modeling state as `{ loading?: boolean; data?: User; error?: string }` allows `{ loading: true, data: user, error: "boom" }` simultaneously and forces defensive non-null assertions (`data!`) downstream.
3. **Primitive obsession swaps IDs silently:** Typing `userId: string` and `orgId: string` lets callers pass `(orgId, userId)` in reversed order without a single compiler diagnostic.
4. **Type-assertion lies at I/O boundaries:** Writing `const payload = (await res.json()) as WebhookEvent` bypasses runtime validation, letting malformed external JSON detonate deep inside business logic.

## Production Patterns

### 1. Hardened TypeScript 5.7+ `tsconfig.json` Baseline
Turn on every soundness flag that closes unchecked indexing, optional-vs-undefined ambiguity, and ambiguous type/value import elision.

```json
{
  "compilerOptions": {
    "target": "ES2023",
    "module": "NodeNext",
    "moduleResolution": "NodeNext",
    "strict": true,
    "noUncheckedIndexedAccess": true,
    "exactOptionalPropertyTypes": true,
    "verbatimModuleSyntax": true,
    "noImplicitOverride": true,
    "noFallthroughCasesInSwitch": true,
    "noPropertyAccessFromIndexSignature": true,
    "forceConsistentCasingInFileNames": true,
    "moduleDetection": "force",
    "isolatedModules": true,
    "skipLibCheck": true
  }
}
```

### 2. Zero-Cost Branded IDs, Exhaustive Discriminated Unions, `satisfies` & Boundary Parsing
Encode domain invariants directly into types with zero runtime allocation overhead, preserve literal config inference via `satisfies`, and narrow `unknown` inputs at system edges before minting branded domain values.

```ts
declare const __brand: unique symbol;
export type Brand<T, B extends string> = T & { readonly [__brand]: B };

export type UserId = Brand<string, 'UserId'>;
export type OrgId = Brand<string, 'OrgId'>;

export function parseUserId(raw: unknown): UserId {
  if (typeof raw !== 'string' || !/^usr_[a-zA-Z0-9]{12,32}$/.test(raw)) {
    throw new TypeError(`Invalid UserId format: ${String(raw)}`);
  }
  return raw as UserId;
}

// Impossible states are unrepresentable; switch blocks enforce compile-time exhaustiveness
export type BillingState =
  | { readonly kind: 'trial'; readonly endsAtIso: string }
  | { readonly kind: 'active'; readonly plan: 'pro' | 'team'; readonly seats: number }
  | { readonly kind: 'past_due'; readonly retryCount: number; readonly invoiceUrl: string };

export function assertNever(unhandled: never): never {
  throw new Error(`Unhandled discriminated union member: ${JSON.stringify(unhandled)}`);
}

export function describeBillingBanner(state: BillingState): string {
  switch (state.kind) {
    case 'trial':
      return `Trial ends ${state.endsAtIso}`;
    case 'active':
      return `${state.plan.toUpperCase()} (${state.seats} seats)`;
    case 'past_due':
      return `Payment retry #${state.retryCount}: ${state.invoiceUrl}`;
    default:
      return assertNever(state);
  }
}

// `satisfies` validates shape WITHOUT widening literal keys or numeric constants
export interface RoutePolicy {
  readonly auth: 'public' | 'session' | 'admin';
  readonly rateLimitPerMin: number;
}

export const ROUTE_POLICIES = {
  '/api/health': { auth: 'public', rateLimitPerMin: 300 },
  '/api/billing/portal': { auth: 'session', rateLimitPerMin: 20 },
  '/api/admin/audit': { auth: 'admin', rateLimitPerMin: 30 },
} as const satisfies Record<string, RoutePolicy>;

export type RegisteredRoute = keyof typeof ROUTE_POLICIES;
```

## Hard Rules (NEVER)
- **NEVER** use `any`, `@ts-ignore`, or non-null postfix `!` assertions in production application modules (if suppression is unavoidable on a vendor bug, use `@ts-expect-error` with an inline root-cause explanation so the compiler alerts when fixed).
- **NEVER** cast unvalidated external inputs (`req.body`, `res.json()`, `JSON.parse()`, `process.env`, `localStorage`, raw SQL rows) with `as MyType`; accept `unknown` and parse through a runtime validator (Zod, Valibot, or explicit type guard).
- **NEVER** annotate constant maps as `const R: Record<string, Spec> = { ... }` when downstream callers need exact key unions — use `as const satisfies Record<string, Spec>`.
- **NEVER** mix runtime and type-only imports under `verbatimModuleSyntax`; explicitly mark erased imports with `import type { Foo }` or `import { type Foo }`.
- **NEVER** catch errors as untyped `catch (err: any)`; narrow `err instanceof Error` from default `unknown`.

## Verification Gate
1. Run `tsc --noEmit` with `strict`, `noUncheckedIndexedAccess`, `exactOptionalPropertyTypes`, and `verbatimModuleSyntax` enabled and confirm `0` diagnostics.
2. Grep changed `.ts`/`.tsx` files to confirm zero occurrences of `: any`, `as any`, `@ts-ignore`, or unvalidated `.json() as `.
3. Add a temporary variant to any core discriminated union and verify `tsc --noEmit` immediately flags every unhandled `switch` statement via `assertNever`.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
