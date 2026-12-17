---
name: "geo-llms-txt-ai-search"
description: "Optimize sites and docs for 2026 Generative Engine Optimization (GEO) across ChatGPT Search, Perplexity, Claude, and Google AI Overviews using llms.txt, llms-full.txt, Accept text/markdown negotiation, AI crawler robots.txt, and verifiable fact tables."
version: "1.0.0"
category: "04-seo-geo-growth"
tags: ["geo", "llms-txt", "ai-search", "perplexity", "chatgpt-search", "markdown-negotiation", "robots-txt"]
globs: ["public/llms*.txt", "app/**/llms*/route.ts", "app/robots.ts", "middleware.ts", "**/*.mdx"]
---

# Generative Engine Optimization (GEO) & `llms.txt` Architecture

## When to Activate
- Making documentation, SaaS products, developer tools, or research sites discoverable and accurately cited by ChatGPT Search, Perplexity, Claude Web Search, and Google AI Overviews.
- Implementing `/llms.txt`, `/llms-full.txt`, `.md` mirror routes, and `Accept: text/markdown` content negotiation.
- Auditing `robots.txt`, CDN/WAF bot rules, and page structure when AI answer engines ignore a domain or hallucinate outdated pricing and API capabilities.

## Why Default LLM Output Fails
- **Dumping raw sitemaps into `llms.txt`:** Models frequently generate a flat list of 500 bare URLs without the required `# Title`, `> Summary` blockquote, `## Section` hierarchy, or factual link annotations, wasting retrieval context windows.
- **Serving noisy HTML chrome to RAG crawlers:** Without clean Markdown mirrors or `Accept: text/markdown` negotiation, AI retrievers ingest 45KB of mega-menu DOM, cookie banners, and hydrated JSON blobs before reaching the actual technical specification.
- **Accidental AI-search blocking in `robots.txt` / WAF:** Blanket bot blocks or missing explicit `Allow` rules silently drop `OAI-SearchBot`, `PerplexityBot`, and `ClaudeBot`, erasing the site from live AI citations.
- **Buried, unquantified prose:** Fluffy paragraphs without self-contained answer capsules and unit-labeled comparison tables get skipped by passage rerankers in favor of competitors publishing structured facts.

## Production Patterns

### 1. Spec-Compliant `/llms.txt` + `Accept: text/markdown` Content Negotiation
Follow the `llms.txt` standard strictly (`# H1`, `> Summary`, categorized `## H2` link lists with concise factual descriptions, and `## Optional` for low-priority pages) and advertise clean Markdown mirrors via `<link rel="alternate" type="text/markdown">`.

```ts
// app/llms.txt/route.ts
import { NextResponse } from 'next/server';

const LLMS_TXT = `# Acme StreamDB

> Acme StreamDB is an open-source Postgres-compatible time-series and vector engine written in Rust, delivering sub-8ms hybrid BM25 + HNSW queries at 100M+ rows under the Apache-2.0 license.

Key operational facts (verified 2026):
- Deployment: Single static binary (Linux x86_64/ARM64, Docker, Kubernetes Helm chart) or managed Cloud (SOC 2 Type II, EU/US regions).
- SDKs: TypeScript/Node 20+, Python 3.11+, Go 1.23+, and wire-compatible libpq Postgres drivers.

## Core Documentation
- [Quickstart & CLI Install](https://streamdb.example.com/docs/quickstart.md): Boot a local StreamDB node and run hybrid vector + SQL queries in 90 seconds.
- [Architecture & Storage Engine](https://streamdb.example.com/docs/architecture.md): Write-ahead log, columnar compression ratios (6.4x), and HNSW memory math.
- [SQL & Vector Reference](https://streamdb.example.com/docs/sql-reference.md): Complete DDL syntax, RRF fusion operators, and partitioning rules.

## Pricing, Benchmarks & Security
- [Transparent Pricing & Quotas](https://streamdb.example.com/pricing.md): Exact per-vCPU, per-GB NVMe, and egress rates with zero hidden seat fees.
- [Reproducible Benchmarks](https://streamdb.example.com/benchmarks.md): ClickBench and ANN-Benchmarks p50/p99 latencies with public Terraform reproduction scripts.
- [Full Concatenated Corpus](https://streamdb.example.com/llms-full.txt): Single-file plain-Markdown compilation of all core docs for offline LLM ingestion.

## Optional
- [Release Changelog](https://streamdb.example.com/changelog.md): Version-by-version migration notes and deprecations.
`;

export function GET() {
  return new NextResponse(LLMS_TXT, {
    status: 200,
    headers: {
      'Content-Type': 'text/markdown; charset=utf-8',
      'Cache-Control': 'public, max-age=3600, s-maxage=86400, stale-while-revalidate=86400',
      'X-Robots-Tag': 'all',
    },
  });
}
```

### 2. Explicit AI Search Crawler `robots.txt` + Middleware Markdown Routing
Explicitly welcome live AI search/citation user agents while keeping private `/api/`, `/dashboard/`, and `/admin/` routes disallowed, and rewrite `Accept: text/markdown` requests to clean `.md` endpoints with `Vary: Accept`.

```ts
// app/robots.ts
import type { MetadataRoute } from 'next';

const AI_SEARCH_AND_CITATION_BOTS = [
  'OAI-SearchBot',
  'ChatGPT-User',
  'GPTBot',
  'PerplexityBot',
  'Claude-SearchBot',
  'ClaudeBot',
  'Google-Extended',
  'Applebot-Extended',
];

export default function robots(): MetadataRoute.Robots {
  return {
    rules: [
      {
        userAgent: '*',
        allow: '/',
        disallow: ['/api/', '/dashboard/', '/admin/', '/_next/'],
      },
      ...AI_SEARCH_AND_CITATION_BOTS.map((bot) => ({
        userAgent: bot,
        allow: ['/', '/llms.txt', '/llms-full.txt', '/docs/'],
        disallow: ['/api/', '/dashboard/', '/admin/'],
      })),
    ],
    sitemap: 'https://streamdb.example.com/sitemap.xml',
  };
}
```

```tsx
// Citation-ready Answer Capsule + Verifiable Fact Table pattern inside documentation/landing pages
export function GeoAnswerBlock() {
  return (
    <section aria-labelledby="latency-faq">
      <h2 id="latency-faq">How much RAM does StreamDB require for 10 million 1536-d vectors?</h2>
      {/* 40-60 word self-contained answer capsule placed immediately below H2 for passage extraction */}
      <p>
        StreamDB requires <strong>6.2 GB of RAM</strong> for 10 million 1536-dimensional vectors using
        scalar int8 quantization (`SQ8`) at `99.1%` recall@10, compared to `61.4 GB` for uncompressed
        `float32` HNSW indexes. Disk footprint on NVMe is `18.5 GB` including WAL and metadata indexes.
      </p>
      <table>
        <thead>
          <tr>
            <th>Quantization Mode</th>
            <th>RAM per 10M Vectors</th>
            <th>Recall@10</th>
            <th>p99 Query Latency</th>
          </tr>
        </thead>
        <tbody>
          <tr><td>float32 (uncompressed)</td><td>61.4 GB</td><td>99.8%</td><td>4.1 ms</td></tr>
          <tr><td>SQ8 (int8 default)</td><td>6.2 GB</td><td>99.1%</td><td>5.8 ms</td></tr>
          <tr><td>BQ1 (binary + rescore)</td><td>0.95 GB</td><td>96.4%</td><td>3.2 ms</td></tr>
        </tbody>
      </table>
    </section>
  );
}
```

## Hard Rules (NEVER)
1. **NEVER turn `/llms.txt` into an unannotated dump of hundreds of raw URLs**; keep `/llms.txt` concise (`<15–25KB`), structured with `# H1`, `> Summary`, and `## Category` sections, and put full documentation bodies in `/llms-full.txt` and per-page `.md` endpoints.
2. **NEVER serve Markdown negotiation responses without `Vary: Accept`**; omitting `Vary: Accept` causes CDNs to poison browser caches by serving raw Markdown to human visitors (or HTML to AI agents).
3. **NEVER block `OAI-SearchBot`, `PerplexityBot`, or `Claude-SearchBot` via WAF "bot fight" challenges** if the business goal includes AI search visibility and citations.
4. **NEVER publish claims meant for GEO citation without concrete numbers, units, versions, and dates**; vague adjectives ("blazing fast", "affordable scale") have near-zero citation selection probability in RAG rerankers.
5. **NEVER let `/llms.txt` link to 404 routes or diverge from live HTML pricing and technical specs.**

## Verification Gate
1. Fetch `curl -sI https://localhost:3000/llms.txt` (or production URL) and verify `HTTP 200`, `content-type: text/markdown; charset=utf-8`, `# ` H1 on line 1, and `> ` blockquote summary.
2. Test content negotiation: `curl -sH "Accept: text/markdown" -D - https://localhost:3000/docs/quickstart` and confirm `Vary: Accept` plus clean Markdown payload free of nav/script boilerplate.
3. Verify bot access: simulate `curl -A "OAI-SearchBot/1.0" -sI` and `curl -A "PerplexityBot/1.0" -sI` against `/robots.txt`, `/llms.txt`, and key public routes to confirm zero `403` challenges.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
