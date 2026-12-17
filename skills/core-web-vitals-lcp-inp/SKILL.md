---
name: "core-web-vitals-lcp-inp"
description: "Engineer sub-1.8s LCP, sub-100ms INP, and under-0.02 CLS by prioritizing eager high-fetchpriority hero media, metric-matched swap web fonts, scheduler.yield() long-task chunking, aspect-ratio layout reservation, and off-critical-path analytics."
version: "1.0.0"
category: "04-seo-geo-growth"
tags: ["core-web-vitals", "lcp", "inp", "cls", "web-performance", "fonts", "lighthouse"]
globs: ["app/**/*.tsx", "src/**/*.tsx", "**/*.css", "next.config.*"]
---

# Core Web Vitals Engineering (`LCP < 1.8s`, `INP < 100ms`, `CLS < 0.02`)

## When to Activate
- Optimizing marketing landing pages, e-commerce catalogs, documentation hubs, or SaaS apps failing Google Core Web Vitals field metrics (CrUX p75).
- Fixing slow Largest Contentful Paint (`LCP > 2.5s`), sluggish click/keyboard responsiveness (`INP > 200ms`), or layout jumps (`CLS > 0.1`).
- Reviewing hero sections, custom font loading, image components, heavy filter handlers, and third-party tracking scripts before production launch.

## Why Default LLM Output Fails
- **Lazy-loading or JS-hiding the LCP hero element:** LLMs routinely apply `loading="lazy"` to every `<img>` on a page or wrap the hero section in a Framer Motion `initial={{ opacity: 0 }}` client wrapper, delaying LCP paint until hydration finishes (`+900ms–1.8s` penalty).
- **Missing `sizes` and intrinsic dimensions on images:** Omitting `width`/`height` or `aspect-ratio` triggers layout shifts (`CLS`), while omitting `sizes` on Next.js `<Image fill>` forces mobile phones to download `3840px` desktop bundles.
- **Unadjusted web font swaps:** Loading external Google Fonts CSS over a separate TCP handshake without metric-matched fallback overrides causes jarring multiline reflows when the web font arrives.
- **Monolithic `>50ms` synchronous event handlers:** Running fuzzy search, big React tree updates, and analytics serialization synchronously inside `onClick`/`onChange` blocks the main thread from painting the next visual frame, spiking `INP`.

## Production Patterns

### 1. Sub-1.8s LCP Hero Image + Zero-CLS Metric-Matched Font Configuration
Render the LCP hero element directly in Server Component HTML with `priority` (`fetchPriority="high"` + `loading="eager"`), accurate responsive `sizes`, reserved aspect ratio, and self-hosted metric-adjusted WOFF2 fonts.

```tsx
// app/layout.tsx — Self-hosted WOFF2 with metric-adjusted fallback (adjustFontFallback: true)
import localFont from 'next/font/local';
import type { ReactNode } from 'react';

const displaySans = localFont({
  src: './fonts/GeistVF.woff2',
  variable: '--font-geist-sans',
  display: 'swap',
  preload: true,
  adjustFontFallback: 'Arial', // Generates size-adjust / ascent-override CSS to prevent font-swap CLS
});

export default function RootLayout({ children }: { children: ReactNode }) {
  return (
    <html lang="en" className={displaySans.variable}>
      <body>{children}</body>
    </html>
  );
}
```

```tsx
// src/components/marketing/hero-stage.tsx — Server-rendered LCP hero (ZERO opacity-0 JS gate!)
import Image from 'next/image';

export function HeroStage() {
  return (
    <section className="mx-auto grid max-w-6xl grid-cols-1 items-center gap-8 px-6 py-12 lg:grid-cols-12">
      <div className="lg:col-span-6">
        <h1 className="text-4xl font-semibold tracking-tight text-balance">
          Observe every Postgres query at sub-millisecond overhead
        </h1>
        <p className="mt-4 text-base text-ink-secondary">
          Zero-agent eBPF telemetry streamed straight to ClickHouse.
        </p>
      </div>

      {/* Explicit aspect-[16/10] reserves exact box geometry before bytes arrive (CLS = 0.000) */}
      <div className="relative aspect-[16/10] w-full overflow-hidden rounded-lg border border-border-subtle bg-surface-sunken lg:col-span-6">
        <Image
          src="/media/query-flamegraph-hero.avif"
          alt="Live Postgres eBPF flamegraph showing p99 lock contention breakdown"
          width={1280}
          height={800}
          priority // Emits fetchpriority="high", loading="eager", and <link rel="preload">
          sizes="(max-width: 1024px) 100vw, 576px"
          className="h-full w-full object-cover"
        />
      </div>
    </section>
  );
}
```

### 2. Sub-100ms INP: Paint Immediate Feedback, Yield Main Thread (`scheduler.yield`), Then Compute
Let the browser paint active button/input feedback in the very first frame before executing expensive filtering, chart recalculation, or telemetry batching.

```tsx
// src/lib/perf/yield-to-main.ts
export function yieldToMain(): Promise<void> {
  const g = globalThis as unknown as { scheduler?: { yield?: () => Promise<void> } };
  if (typeof g.scheduler?.yield === 'function') {
    return g.scheduler.yield();
  }
  return new Promise((resolve) => {
    setTimeout(resolve, 0);
  });
}

// Usage inside heavy interactive handler (keeps INP < 60ms even under 4x CPU throttle)
import { startTransition } from 'react';

export async function runResponsiveFilter<T>(
  onImmediateUiFeedback: () => void,
  computeHeavyResult: () => T,
  onCommitResult: (result: T) => void,
) {
  // 1. Synchronous lightweight state update so browser paints pressed/loading visual immediately
  onImmediateUiFeedback();

  // 2. Yield control so the browser commits the paint frame before heavy CPU work starts
  await yieldToMain();

  // 3. Execute heavy transform and commit inside a non-blocking React transition
  const computed = computeHeavyResult();
  startTransition(() => {
    onCommitResult(computed);
  });
}
```

## Hard Rules (NEVER)
1. **NEVER put `loading="lazy"` on the above-the-fold LCP image** or hide the LCP headline/image behind `opacity: 0` waiting for client JS hydration to animate it in.
2. **NEVER use Next.js `<Image fill>` or responsive `srcset` without an accurate `sizes` attribute** matching actual rendered CSS column widths.
3. **NEVER render images, video embeds, ad/banner slots, or async widgets without reserved dimensions** (`width` + `height`, `aspect-ratio`, or `min-height` matching loaded height).
4. **NEVER block input events (`pointerdown`, `click`, `keydown`) with synchronous tasks `>50ms`** or synchronous `thirdPartyAnalytics.track()` network/serialization work before yielding to paint.
5. **NEVER load third-party chat widgets, heatmaps, or tag managers in `<head>` without `defer` / Next.js `<Script strategy="lazyOnload">`.**

## Verification Gate
1. Inspect raw SSR HTML of the target route (`curl -s http://localhost:3000 | rg 'fetchpriority="high"|loading="lazy"'`) and verify the hero LCP asset has `fetchpriority="high"`, does NOT have `loading="lazy"`, and is present at full opacity without JS.
2. Run Chrome DevTools / Lighthouse under **Mobile + 4x CPU slowdown + Slow 4G** and verify: `LCP <= 1.8s`, `CLS <= 0.02`, and `Total Blocking Time <= 150ms`.
3. Click through every filter, tab, modal, and search input with the Chrome Performance `Interactions` lane recording (4x CPU throttle) and verify every interaction commits next paint in `< 100ms` (`INP`).

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
