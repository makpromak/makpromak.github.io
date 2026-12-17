---
name: "anti-slop-editorial-ui"
description: "Eliminate generic AI-generated frontend cliches by enforcing editorial typography pairing, asymmetric layout rhythm, tabular-nums data precision, hairline structural grids, and complete 4-state UI coverage (loading, empty, error, populated)."
version: "1.0.0"
category: "03-frontend-react-nextjs"
tags: ["ui-design", "editorial-ui", "anti-slop", "typography", "empty-states", "frontend-craft", "ux"]
globs: ["**/*.tsx", "**/*.jsx", "**/*.css"]
---

# Anti-Slop Editorial UI Craft

## When to Activate
- Designing or redesigning web apps, SaaS dashboards, developer tools, admin consoles, or marketing interfaces from scratch.
- Reviewing AI-generated UI code that looks unmistakably synthetic ("purple neon glow + 3 centered sparkle icon cards + fake stats").
- Hardening production views to ensure complete resilience across loading, empty, error, and overflow data states.

## Why Default LLM Output Fails
- **Statistical average "AI slop" palette & layout:** Left unchecked, LLMs default to `from-indigo-500 via-purple-500 to-pink-500` gradients, glowing blurred orbs, pill badges with sparkle emojis, centered hero stacks followed by three identical rounded cards, and fabricated vanity metrics (`99.99% AI Accuracy`, `10,000+ Happy Teams`).
- **Typographic flatness:** Models render headlines, prose, and numeric tables in one uncalibrated system sans weight without tight display tracking, constrained reading measure (`60–72ch`), or `tabular-nums` alignment for changing digits.
- **Happy-path-only rendering:** Models ship only the populated state with idealized 12-character strings, crashing visually when data is empty, slow, errored, zero-valued, or contains 90-character real customer filenames.

## Production Patterns

### 1. Asymmetric Editorial Header + Hairline Structural Grid (Zero Neon Clichés)
Anchor layouts along a crisp left reading axis with high-contrast ink hierarchy, `1px` structural borders instead of floating drop-shadow cards, and monospace `tabular-nums` telemetry.

```tsx
// src/components/ledger/settlement-overview.tsx
interface SettlementSummary {
  periodLabel: string;
  clearedCents: number;
  pendingCents: number;
  disputeRateBps: number;
}

const usd = new Intl.NumberFormat('en-US', { style: 'currency', currency: 'USD' });

export function SettlementOverview({ data }: { data: SettlementSummary }) {
  return (
    <section aria-labelledby="settlement-heading" className="border-y border-border-subtle bg-surface-raised">
      <div className="mx-auto grid max-w-6xl grid-cols-1 lg:grid-cols-12">
        {/* Asymmetric 5/7 split replaces centered symmetric card monotony */}
        <div className="border-b border-border-subtle p-6 lg:col-span-5 lg:border-r lg:border-b-0 lg:p-8">
          <p className="font-mono text-xs uppercase tracking-widest text-ink-muted">
            Window · {data.periodLabel}
          </p>
          <h2 id="settlement-heading" className="mt-2 text-2xl font-semibold tracking-tight text-balance text-ink-primary">
            Cleared volume &amp; reserve exposure
          </h2>
          <p className="mt-3 max-w-[54ch] text-sm leading-relaxed text-pretty text-ink-secondary">
            Figures reconcile directly against bank settlement batches at 00:00 UTC without rounding estimates.
          </p>
        </div>

        <dl className="grid grid-cols-1 divide-y divide-border-subtle sm:grid-cols-3 sm:divide-x sm:divide-y-0 lg:col-span-7">
          <div className="p-6 lg:p-8">
            <dt className="text-xs font-medium text-ink-secondary">Cleared net</dt>
            <dd className="mt-2 font-mono text-2xl font-semibold tracking-tight text-ink-primary tabular-nums">{usd.format(data.clearedCents / 100)}</dd>
          </div>
          <div className="p-6 lg:p-8">
            <dt className="text-xs font-medium text-ink-secondary">In rolling hold</dt>
            <dd className="mt-2 font-mono text-2xl font-semibold tracking-tight text-ink-primary tabular-nums">{usd.format(data.pendingCents / 100)}</dd>
          </div>
          <div className="p-6 lg:p-8">
            <dt className="text-xs font-medium text-ink-secondary">Dispute ratio</dt>
            <dd className="mt-2 font-mono text-2xl font-semibold tracking-tight text-ink-primary tabular-nums">{(data.disputeRateBps / 100).toFixed(2)}%</dd>
          </div>
        </dl>
      </div>
    </section>
  );
}
```

### 2. Mandatory 4-State View Contract (`loading` | `error` | `empty` | `populated`)
Every asynchronous collection or widget must handle all four operational states with geometry-preserving skeletons and actionable recovery.

```tsx
// src/components/webhooks/webhook-endpoints-list.tsx
export interface WebhookEndpoint {
  id: string;
  url: string;
  lastStatus: number | null;
}

type EndpointsViewState =
  | { kind: 'loading' }
  | { kind: 'error'; reason: string; requestId: string; onRetry: () => void }
  | { kind: 'populated'; items: WebhookEndpoint[]; onCreate: () => void };

export function WebhookEndpointsList({ state }: { state: EndpointsViewState }) {
  // 1. LOADING: Geometry-matched skeleton rows (never a jarring full-page spinner)
  if (state.kind === 'loading') {
    return (
      <div role="status" aria-label="Loading webhook endpoints" className="divide-y divide-border-subtle border border-border-subtle">
        {[0, 1, 2].map((row) => (
          <div key={row} className="flex items-center justify-between p-4">
            <div className="h-4 w-64 animate-pulse rounded bg-surface-sunken" />
            <div className="h-4 w-16 animate-pulse rounded bg-surface-sunken" />
          </div>
        ))}
      </div>
    );
  }

  // 2. ERROR: Honest failure reason, support request ID, and direct retry button
  if (state.kind === 'error') {
    return (
      <div role="alert" className="rounded-card border border-status-danger/40 bg-surface-raised p-6">
        <h3 className="text-sm font-semibold text-ink-primary">Unable to load webhook endpoints</h3>
        <p className="mt-1 text-sm text-ink-secondary">{state.reason}</p>
        <div className="mt-4 flex items-center gap-4">
          <button type="button" onClick={state.onRetry} className="rounded bg-ink-primary px-3 py-1.5 text-xs font-medium text-surface-raised">
            Retry request
          </button>
          <span className="font-mono text-xs text-ink-muted">ref: {state.requestId}</span>
        </div>
      </div>
    );
  }

  // 3. EMPTY: Explain what belongs here and offer the exact primary creation trigger
  if (state.items.length === 0) {
    return (
      <div className="rounded-card border border-dashed border-border-strong bg-surface-sunken/50 p-8 text-left">
        <h3 className="text-sm font-semibold text-ink-primary">No webhook destinations configured</h3>
        <p className="mt-1 max-w-[52ch] text-sm text-ink-secondary">
          Receive signed HTTP POST events whenever invoices settle or subscriptions renew.
        </p>
        <button type="button" onClick={state.onCreate} className="mt-4 rounded bg-accent-brand px-3.5 py-2 text-xs font-medium text-accent-brand-ink">
          Add HTTPS endpoint
        </button>
      </div>
    );
  }

  // 4. POPULATED: Overflow-safe truncation (`min-w-0 truncate`) for real-world long URLs
  return (
    <ul className="divide-y divide-border-subtle border border-border-subtle bg-surface-raised">
      {state.items.map((ep) => (
        <li key={ep.id} className="flex items-center justify-between gap-4 p-4">
          <span className="min-w-0 truncate font-mono text-xs text-ink-primary" title={ep.url}>
            {ep.url}
          </span>
          <span className="shrink-0 font-mono text-xs text-ink-secondary tabular-nums">
            {ep.lastStatus ? `HTTP ${ep.lastStatus}` : 'Never triggered'}
          </span>
        </li>
      ))}
    </ul>
  );
}
```

## Hard Rules (NEVER)
1. **NEVER ship default AI-cliché aesthetics**: unprompted indigo/violet/magenta neon gradients, floating blurred background blobs, decorative sparkle icons, or symmetric 3-equal-card feature rows with vague adjectives.
2. **NEVER invent fake statistics, fake testimonials, or dummy Latin filler text** (`+340% Productivity`, `Trusted by 50,000+ developers`, or synthetic copy); use real domain examples or ask for verified numbers.
3. **NEVER render numbers, prices, counters, durations, or table columns without `tabular-nums`** (`font-variant-numeric: tabular-nums`).
4. **NEVER ship a data-driven component that omits `loading`, `empty`, or `error` states**, or fails horizontally when given a 100-character unspaced string (`min-w-0` + `truncate` is mandatory inside flex/grid children).
5. **NEVER center-align body paragraphs longer than two lines** or allow prose line length to exceed `75ch`.

## Verification Gate
1. Scan for AI-slop gradient defaults: `rg "from-(indigo|purple|violet|fuchsia)-" src/` and remove any unrequested neon gradient decoration.
2. Verify numeric alignment: inspect every currency, counter, percentage, and timestamp element to confirm `tabular-nums` is applied.
3. Stress-test all 4 states (`loading`, `empty`, `error`, `populated` with 120-char strings and `0` values) at `375px` mobile and `1440px` desktop widths with zero horizontal scrollbar overflow.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
