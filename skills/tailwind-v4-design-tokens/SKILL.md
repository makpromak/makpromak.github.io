---
name: "tailwind-v4-design-tokens"
description: "Configure Tailwind CSS v4 CSS-first design systems using @import tailwindcss, @theme inline blocks, perceptual OKLCH semantic surface/ink/border tokens, dark-mode elevation hierarchy, fluid clamp typography, and accessible focus-visible rings."
version: "1.0.0"
category: "03-frontend-react-nextjs"
tags: ["tailwind-v4", "design-tokens", "oklch", "css-variables", "dark-mode", "typography", "design-system"]
globs: ["**/*.css", "**/*.tsx", "postcss.config.*", "vite.config.*"]
---

# Tailwind CSS v4 & OKLCH Design Tokens

## When to Activate
- Bootstrapping or migrating styling architecture to Tailwind CSS v4 (`@tailwindcss/postcss` or `@tailwindcss/vite`).
- Establishing a multi-theme (`light` / `dark` / brand) token layer with semantic surfaces, borders, inks, and fluid type scales.
- Eliminating scattered arbitrary hex classes (`bg-[#14161b]`, `text-[#9ca3af]`) and legacy `tailwind.config.js` sprawl.
- Fixing inconsistent dark-mode contrast, muddy drop shadows, or invisible keyboard focus states across interactive primitives.

## Why Default LLM Output Fails
- **Obsolete Tailwind v3 boilerplate:** LLMs still emit `@tailwind base; @tailwind components; @tailwind utilities;` and generate huge `tailwind.config.js` files with `theme.extend.colors`, bypassing Tailwind v4's native CSS `@import "tailwindcss";` and `@theme` engine.
- **Raw palette leakage instead of semantic tokens:** Components hardcode `bg-white dark:bg-slate-900 text-slate-900 dark:text-slate-100 border-slate-200 dark:border-slate-800` on every card, making theme shifts and elevation consistency brittle.
- **sRGB/HSL perceptual distortion:** Using HSL lightness steps creates uneven perceived brightness jumps across hues; OKLCH guarantees predictable perceptual contrast across neutral and accent ramps.
- **Muddy dark-mode shadows:** Applying heavy black `shadow-xl` on a `#0b0c0e` dark canvas yields invisible mud instead of crisp luminance elevation and subtle `1px` top-edge hairlines.

## Production Patterns

### 1. CSS-First Tailwind v4 Entrypoint with Two-Tier OKLCH Semantic Tokens
Separate raw theme-switched CSS custom properties (`:root` and `[data-theme="dark"]`) from Tailwind utility generation (`@theme inline`) so components write `bg-surface-raised text-ink-primary border-border-subtle` once without duplicating `dark:` prefixes everywhere.

```css
/* src/styles/app.css */
@import "tailwindcss";

/* Explicit attribute + class dark variant for deterministic SSR theme hydration */
@custom-variant dark (&:where([data-theme="dark"], [data-theme="dark"] *, .dark, .dark *));

:root {
  /* Layer 1: Perceptual OKLCH semantic tokens — Light Canvas */
  --surface-canvas: oklch(0.985 0.003 260);
  --surface-raised: oklch(1 0 0);
  --surface-sunken: oklch(0.958 0.005 260);
  --surface-overlay: oklch(1 0 0 / 0.88);

  --ink-primary: oklch(0.18 0.012 260);
  --ink-secondary: oklch(0.42 0.015 260);
  --ink-muted: oklch(0.56 0.012 260);

  --border-subtle: oklch(0.18 0.012 260 / 0.09);
  --border-strong: oklch(0.18 0.012 260 / 0.18);

  --accent-brand: oklch(0.54 0.19 258);
  --accent-brand-ink: oklch(0.99 0.005 258);
  --status-danger: oklch(0.56 0.21 27);
}

[data-theme="dark"],
.dark {
  /* Dark mode elevates via subtle lightness steps (+3% to +6% L), never muddy shadows */
  --surface-canvas: oklch(0.145 0.008 260);
  --surface-raised: oklch(0.185 0.01 260);
  --surface-sunken: oklch(0.12 0.007 260);
  --surface-overlay: oklch(0.215 0.012 260 / 0.9);

  --ink-primary: oklch(0.955 0.006 260);
  --ink-secondary: oklch(0.74 0.012 260);
  --ink-muted: oklch(0.58 0.012 260);

  --border-subtle: oklch(0.98 0.005 260 / 0.08);
  --border-strong: oklch(0.98 0.005 260 / 0.16);

  --accent-brand: oklch(0.68 0.17 255);
  --accent-brand-ink: oklch(0.14 0.015 255);
  --status-danger: oklch(0.66 0.19 25);
}

/* Layer 2: Bind semantic tokens + fluid typography directly into Tailwind v4 utilities */
@theme inline {
  --color-surface-canvas: var(--surface-canvas);
  --color-surface-raised: var(--surface-raised);
  --color-surface-sunken: var(--surface-sunken);
  --color-surface-overlay: var(--surface-overlay);

  --color-ink-primary: var(--ink-primary);
  --color-ink-secondary: var(--ink-secondary);
  --color-ink-muted: var(--ink-muted);

  --color-border-subtle: var(--border-subtle);
  --color-border-strong: var(--border-strong);

  --color-accent-brand: var(--accent-brand);
  --color-accent-brand-ink: var(--accent-brand-ink);
  --color-status-danger: var(--status-danger);

  --font-sans: var(--font-geist-sans), ui-sans-serif, system-ui, sans-serif;
  --font-mono: var(--font-geist-mono), ui-monospace, SFMono-Regular, monospace;

  --text-display: clamp(2.125rem, 1.5rem + 2.4vw, 3.5rem);
  --text-heading: clamp(1.375rem, 1.15rem + 0.9vw, 1.875rem);
  --radius-card: 0.625rem;
}

@layer base {
  body {
    background-color: var(--color-surface-canvas);
    color: var(--color-ink-primary);
    font-feature-settings: "cv02", "cv03", "cv04", "cv11";
    -webkit-font-smoothing: antialiased;
  }
}
```

### 2. Token-Driven Component Primitive with Strict `focus-visible` Ring Discipline
Consume semantic utilities exclusively—zero raw hex values, zero duplicated `dark:` color overrides, and high-visibility keyboard rings.

```tsx
// src/components/ui/metric-tile.tsx
import type { ReactNode } from 'react';

interface MetricTileProps {
  label: string;
  value: string;
  delta: string;
  onInspect?: () => void;
  icon?: ReactNode;
}

export function MetricTile({ label, value, delta, onInspect, icon }: MetricTileProps) {
  return (
    <article className="rounded-card border border-border-subtle bg-surface-raised p-5 transition-colors hover:border-border-strong">
      <div className="flex items-center justify-between text-ink-secondary">
        <span className="text-xs font-medium uppercase tracking-wider">{label}</span>
        {icon}
      </div>

      <div className="mt-3 flex items-baseline justify-between gap-3">
        <p className="font-mono text-heading font-semibold tracking-tight text-ink-primary tabular-nums">
          {value}
        </p>
        <span className="rounded bg-surface-sunken px-2 py-0.5 font-mono text-xs text-ink-secondary tabular-nums">
          {delta}
        </span>
      </div>

      {onInspect ? (
        <button
          type="button"
          onClick={onInspect}
          className="mt-4 inline-flex items-center rounded px-2.5 py-1.5 text-xs font-medium bg-accent-brand text-accent-brand-ink focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-accent-brand"
        >
          Inspect breakdown
        </button>
      ) : null}
    </article>
  );
}
```

## Hard Rules (NEVER)
1. **NEVER use legacy `@tailwind base; @tailwind components; @tailwind utilities;`** or create new `tailwind.config.js` theme extensions in Tailwind v4 projects; declare tokens in CSS via `@import "tailwindcss";` and `@theme` / `@theme inline`.
2. **NEVER scatter arbitrary hex or RGB classes (`bg-[#1a1d24]`, `text-[rgb(140,145,160)]`) across TSX components**; promote every reusable color, radius, or z-index to a named semantic token in `app.css`.
3. **NEVER remove outlines with `outline-none` or `focus:outline-none` unless paired immediately with a `>= 3:1` contrast `focus-visible:outline-2` or `focus-visible:ring-2` indicator.**
4. **NEVER simulate dark-mode elevation with heavy black drop-shadows**; separate stacked dark surfaces by stepping OKLCH lightness (`0.145` canvas -> `0.185` card -> `0.215` popover) plus `1px` `border-subtle` hairlines.
5. **NEVER hardcode fixed pixel viewport breakpoints for hero headlines** when a smooth `clamp(min, preferred, max)` token prevents awkward mid-tablet wrapping.

## Verification Gate
1. Check for legacy v3 directives or stray config files: `rg "@tailwind (base|components|utilities)" src/` must return zero matches.
2. Check for arbitrary magic color scatter: `rg "(bg|text|border|ring)-\[#" src/` must return zero ad-hoc hex values in UI components.
3. Audit keyboard focus safety: `rg "outline-none" src/` and confirm every occurrence includes an accompanying `focus-visible:ring-` or `focus-visible:outline-` utility on the same element.
4. Build the production CSS bundle (`pnpm build`) and verify both `:root` and `[data-theme="dark"]` satisfy WCAG AA (`>= 4.5:1` body ink, `>= 3:1` UI borders/controls).

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
