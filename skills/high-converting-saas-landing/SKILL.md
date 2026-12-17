---
name: "high-converting-saas-landing"
description: "Build high-converting developer tool and B2B SaaS landing pages with above-the-fold working proof, copyable 1-line CLI/SDK snippets, specific quantified claims, objection-killing comparison matrices, and zero-CLS keyboard-accessible CTAs."
version: "1.0.0"
category: "04-seo-geo-growth"
tags: ["saas-landing", "conversion-rate", "devtool-marketing", "copywriting", "comparison-table", "cta-ux"]
globs: ["app/(marketing)/**/*.tsx", "src/components/marketing/**/*.tsx", "app/page.tsx"]
---

# High-Converting SaaS & Developer Tool Landing Page Engineering

## When to Activate
- Building or overhauling landing pages, product launch pages, pricing sections, or open-source project homepages for developer tools, AI infrastructure, and B2B SaaS.
- Replacing low-converting vague marketing fluff ("Supercharge your workflow with next-gen AI") with concrete technical proof and clear conversion paths.
- Fixing mobile CTA ergonomics, layout shifts during interactive demos, and missing objection-handling sections.

## Why Default LLM Output Fails
- **Zero-information headline buzzwords:** LLMs generate interchangeable headlines ("Unlock Seamless Productivity at Scale") that fail the 5-second test—visitors cannot tell *what the product actually runs, who uses it, or how it integrates*.
- **Decorative mockups instead of working proof:** Instead of an interactive live sandbox or a real 1-line CLI command with deterministic output, default templates render fake decorative cards or vague abstract illustrations.
- **High-friction single CTA:** Forcing skeptical technical buyers into "Book a 45-min Demo" above the fold with no self-serve quickstart, transparent pricing anchor, or architecture comparison triggers immediate bounce.
- **Unverified social proof & shifting buttons:** Models fabricate fake company logos and "+400% ROI" quotes, and build CTA/copy buttons whose width jumps when toggled.

## Production Patterns

### 1. Above-the-Fold 5-Second Clarity Hero + Dual CTA + Copyable Working CLI Proof
State the exact mechanism and measurable outcome in the H1/subhead, pair a high-intent primary CTA with a low-friction technical secondary link, and show real copyable CLI/SDK execution right beside it.

```tsx
// src/components/marketing/devtools-hero.tsx
'use client';

import { useState } from 'react';
import Link from 'next/link';

const INSTALL_CMD = 'npx @acme/pg-guard audit --schema ./prisma/schema.prisma';

export function DevtoolsHero() {
  const [copied, setCopied] = useState(false);

  async function copyInstall() {
    await navigator.clipboard.writeText(INSTALL_CMD);
    setCopied(true);
    setTimeout(() => setCopied(false), 1600);
  }

  return (
    <section className="border-b border-border-subtle bg-surface-canvas py-16 lg:py-24">
      <div className="mx-auto grid max-w-6xl grid-cols-1 items-start gap-10 px-6 lg:grid-cols-12">
        <div className="lg:col-span-6">
          <p className="font-mono text-xs uppercase tracking-widest text-ink-muted">
            Zero-downtime Postgres migration linter · MIT CLI + GitHub App
          </p>
          <h1 className="mt-3 text-4xl font-semibold tracking-tight text-balance text-ink-primary sm:text-5xl">
            Catch table-locking Postgres migrations before CI merges them
          </h1>
          <p className="mt-4 max-w-[54ch] text-base leading-relaxed text-pretty text-ink-secondary">
            Simulates DDL lock queues against your real catalog statistics in under 400ms and rewrites
            unsafe `ALTER TABLE` statements into lock-safe multi-step rollouts.
          </p>

          {/* Dual CTA: High-intent action + low-commitment technical verification */}
          <div className="mt-8 flex flex-wrap items-center gap-3">
            <Link
              href="/signup"
              className="inline-flex min-h-11 items-center justify-center rounded bg-accent-brand px-5 py-2.5 text-sm font-medium text-accent-brand-ink focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-accent-brand"
            >
              Install GitHub App — free up to 5 repos
            </Link>
            <Link
              href="/docs/rules"
              className="inline-flex min-h-11 items-center justify-center rounded border border-border-strong bg-surface-raised px-5 py-2.5 text-sm font-medium text-ink-primary hover:bg-surface-sunken focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-accent-brand"
            >
              Browse 42 lock rules →
            </Link>
          </div>
        </div>

        {/* Above-the-fold working proof: real CLI command + deterministic output */}
        <div className="rounded-card border border-border-strong bg-surface-raised p-4 shadow-xs lg:col-span-6">
          <div className="flex items-center justify-between gap-2 border-b border-border-subtle pb-3">
            <code className="min-w-0 truncate font-mono text-xs text-ink-primary">{INSTALL_CMD}</code>
            <button
              type="button"
              onClick={copyInstall}
              className="inline-flex h-8 w-20 shrink-0 items-center justify-center rounded border border-border-subtle bg-surface-sunken font-mono text-xs text-ink-primary"
            >
              {copied ? 'Copied' : 'Copy'}
            </button>
          </div>
          <pre className="mt-3 overflow-x-auto font-mono text-xs leading-relaxed text-ink-secondary tabular-nums">
{`[FAIL] 20261216_add_status.sql:4
  ALTER TABLE orders ADD COLUMN status text DEFAULT 'open' NOT NULL;
  ├─ Lock acquired : ACCESS EXCLUSIVE (blocks SELECT + INSERT)
  └─ Safe fix      : Add nullable column -> backfill batches -> VALIDATE`}
          </pre>
        </div>
      </div>
    </section>
  );
}
```

### 2. Objection-Killing Technical & Commercial Comparison Matrix
Answer the four real buyer objections directly on the page: *Why not DIY scripts? What is the latency/overhead? Does code/data leave our VPC? What does scale actually cost?*

```tsx
// src/components/marketing/architecture-comparison.tsx
const ROWS = [
  {
    criterion: 'Lock detection method',
    diy: 'Regex grep on raw SQL text (misses implicit index & FK locks)',
    product: 'Real Postgres 17 parser AST + pg_class catalog lock graph',
  },
  {
    criterion: 'Data privacy & VPC boundary',
    diy: 'Manual local scripts with inconsistent developer versions',
    product: 'Stateless CLI runs inside your GitHub Runner; zero row data leaves VPC',
  },
  {
    criterion: 'CI execution time',
    diy: '2–5 min full staging DB restore per pull request',
    product: '380ms median check using schema-only catalog snapshot',
  },
  {
    criterion: 'Pricing & vendor lock-in',
    diy: 'Free upfront, high engineering maintenance & outage cost',
    product: 'Apache-2.0 CLI forever; Team PR bot $49/mo flat (unlimited seats)',
  },
];

export function ArchitectureComparison() {
  return (
    <section aria-labelledby="compare-heading" className="mx-auto max-w-6xl px-6 py-16">
      <h2 id="compare-heading" className="text-2xl font-semibold tracking-tight text-ink-primary">
        How AST lock analysis compares to regex linters &amp; staging restores
      </h2>
      <div className="mt-6 overflow-x-auto border border-border-subtle bg-surface-raised">
        <table className="w-full border-collapse text-left text-sm">
          <thead>
            <tr className="border-b border-border-subtle bg-surface-sunken text-xs uppercase text-ink-secondary">
              <th className="p-4 font-medium">Evaluation Dimension</th>
              <th className="p-4 font-medium">DIY Regex / Staging Restore</th>
              <th className="p-4 font-medium text-ink-primary">Acme pg-guard</th>
            </tr>
          </thead>
          <tbody className="divide-y divide-border-subtle">
            {ROWS.map((row) => (
              <tr key={row.criterion}>
                <th scope="row" className="p-4 font-medium text-ink-primary">{row.criterion}</th>
                <td className="p-4 text-ink-secondary">{row.diy}</td>
                <td className="p-4 font-medium text-ink-primary">{row.product}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </section>
  );
}
```

## Hard Rules (NEVER)
1. **NEVER ship vague category-less hero headlines** ("Empower your team with intelligent automation"); the hero H1 + subhead must state the exact user, mechanism, and concrete outcome in `< 25` words.
2. **NEVER fabricate customer logos, testimonials, star ratings, SOC 2 badges, or benchmark percentages**; only display verified facts provided by the codebase or user, or omit social-proof claims cleanly.
3. **NEVER gate self-serve technical evaluation behind a mandatory sales call or email wall** when a live CLI snippet, interactive example, or public docs link can prove value upfront.
4. **NEVER render interactive CTA or copy buttons below `44x44px` hit height (`min-h-11`) on mobile** or let stateful button labels (`Copy` -> `Copied`) shift surrounding flex layout (`w-20` fixed width prevents reflow).

## Verification Gate
1. **5-Second Cold Read Test:** Read only the hero H1, subhead, and primary proof block; verify an unfamiliar engineer can answer *what it runs, how it installs, and what problem it prevents* without scrolling.
2. **Claim Integrity Audit:** Grep for `%`, `x faster`, `SOC 2`, `HIPAA`, and customer quotes across marketing TSX files and confirm every single claim maps to a real source or user-supplied fact.
3. **Mobile & Keyboard Conversion Pass:** Test at `375px` viewport width and via `Tab` / `Enter` keyboard navigation—confirm primary CTA + proof snippet are visible without horizontal overflow and every button has a visible focus ring and `>= 44px` tap height.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
