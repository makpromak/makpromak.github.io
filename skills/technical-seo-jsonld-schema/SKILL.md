---
name: "technical-seo-jsonld-schema"
description: "Implement lossless technical SEO with unified @graph JSON-LD structured data, stable @id entity cross-references, XSS-safe SSR serialization, self-referencing canonicals, bidirectional x-default hreflang, and truthful XML sitemap lastmod hygiene."
version: "1.0.0"
category: "04-seo-geo-growth"
tags: ["technical-seo", "json-ld", "schema-org", "structured-data", "canonical", "sitemap", "hreflang"]
globs: ["app/**/page.tsx", "app/**/layout.tsx", "app/sitemap.ts", "src/lib/seo/**/*.ts"]
---

# Technical SEO & Unified `@graph` JSON-LD Schema

## When to Activate
- Implementing Schema.org JSON-LD structured data (`Organization`, `WebSite`, `SoftwareApplication`, `Product`, `TechArticle`, `FAQPage`, `BreadcrumbList`) for search engines and knowledge graphs.
- Configuring Next.js / SSR `<head>` metadata: canonical URLs, `hreflang` alternates, `robots` directives, and dynamic XML sitemaps.
- Auditing indexing drops caused by duplicate URL query parameters, disconnected JSON-LD islands, client-only metadata injection, or fake `<lastmod>` timestamps.

## Why Default LLM Output Fails
- **Disconnected JSON-LD script islands:** LLMs paste three separate `<script type="application/ld+json">` tags that repeat `Organization` inline without `@id` URIs, preventing Google and AI knowledge graphs from resolving entity ownership across pages.
- **XSS vulnerability in `dangerouslySetInnerHTML`:** Calling `JSON.stringify(schema)` directly without escaping `<` as `\u003c` lets any user-supplied title or FAQ string containing `</script>` break out into arbitrary script execution.
- **Invisible/spammy schema mismatch:** Emitting `FAQPage` or `AggregateRating` fields in JSON-LD that do not visibly appear on the rendered HTML page triggers Google manual structured-data penalties.
- **Dishonest `new Date()` sitemap timestamps & relative canonicals:** Setting `lastModified: new Date()` on every route during build teaches crawlers to distrust the entire `sitemap.xml`, while relative canonicals or query-polluted canonicals split PageRank.

## Production Patterns

### 1. Connected `@graph` JSON-LD Builder with Stable `@id` Nodes & XSS-Safe SSR Output
Assemble one deterministic `@graph` per page linking `#organization`, `#website`, `#webpage`, `#breadcrumb`, and the primary domain entity (`SoftwareApplication`, `TechArticle`, or `FAQPage`).

```tsx
// src/lib/seo/json-ld.tsx
const SITE_URL = 'https://acme.dev';
const ORG_ID = `${SITE_URL}/#organization`;
const WEBSITE_ID = `${SITE_URL}/#website`;

export interface FaqEntry {
  question: string;
  answer: string;
}

export function buildSoftwarePageGraph(opts: {
  path: string;
  title: string;
  description: string;
  version: string;
  priceUsd: string;
  breadcrumbs: Array<{ name: string; path: string }>;
  visibleFaqs?: FaqEntry[];
}) {
  const pageUrl = new URL(opts.path, SITE_URL).toString();
  const webpageId = `${pageUrl}#webpage`;
  const breadcrumbId = `${pageUrl}#breadcrumb`;

  const graph: Record<string, unknown>[] = [
    {
      '@type': 'Organization',
      '@id': ORG_ID,
      name: 'Acme Systems Inc.',
      url: SITE_URL,
      logo: { '@type': 'ImageObject', url: `${SITE_URL}/brand/logo-512.png`, width: 512, height: 512 },
      sameAs: ['https://github.com/acme-systems', 'https://x.com/acmesystems'],
    },
    {
      '@type': 'WebSite',
      '@id': WEBSITE_ID,
      url: SITE_URL,
      name: 'Acme Systems',
      publisher: { '@id': ORG_ID },
    },
    {
      '@type': 'WebPage',
      '@id': webpageId,
      url: pageUrl,
      name: opts.title,
      description: opts.description,
      isPartOf: { '@id': WEBSITE_ID },
      breadcrumb: { '@id': breadcrumbId },
      about: { '@id': `${pageUrl}#app` },
    },
    {
      '@type': 'SoftwareApplication',
      '@id': `${pageUrl}#app`,
      name: opts.title,
      applicationCategory: 'DeveloperApplication',
      operatingSystem: 'Linux, macOS, Windows',
      softwareVersion: opts.version,
      publisher: { '@id': ORG_ID },
      offers: { '@type': 'Offer', price: opts.priceUsd, priceCurrency: 'USD', availability: 'https://schema.org/InStock', url: pageUrl },
    },
    {
      '@type': 'BreadcrumbList',
      '@id': breadcrumbId,
      itemListElement: opts.breadcrumbs.map((crumb, idx) => ({
        '@type': 'ListItem',
        position: idx + 1,
        name: crumb.name,
        item: new URL(crumb.path, SITE_URL).toString(),
      })),
    },
  ];

  if (opts.visibleFaqs && opts.visibleFaqs.length > 0) {
    graph.push({
      '@type': 'FAQPage',
      '@id': `${pageUrl}#faq`,
      isPartOf: { '@id': webpageId },
      mainEntity: opts.visibleFaqs.map((faq) => ({ '@type': 'Question', name: faq.question, acceptedAnswer: { '@type': 'Answer', text: faq.answer } })),
    });
  }

  return { '@context': 'https://schema.org', '@graph': graph };
}

export function JsonLdScript({ data }: { data: Record<string, unknown> }) {
  // Escape `<` as `\u003c` so user/CMS strings containing `</script>` can never execute XSS
  const safeJson = JSON.stringify(data).replace(/</g, '\\u003c');
  return <script type="application/ld+json" dangerouslySetInnerHTML={{ __html: safeJson }} />;
}
```

### 2. Clean Canonical + `x-default` `hreflang` Metadata & Truthful Sitemap `lastModified`
Strip tracking query parameters from self-referencing canonicals, include `x-default` in every localized cluster, and source `<lastmod>` from real content commit/database timestamps.

```ts
// src/lib/seo/page-metadata.ts
import type { Metadata } from 'next';

const SITE_URL = 'https://acme.dev';

export function buildCanonicalMetadata(opts: {
  cleanPath: string; // e.g. "/docs/cli" — NEVER include ?utm_source or filter query strings
  title: string;
  description: string;
  locales?: Array<{ hreflang: string; path: string }>;
}): Metadata {
  const canonicalUrl = new URL(opts.cleanPath, SITE_URL).toString();
  const languages: Record<string, string> = { 'x-default': canonicalUrl };

  for (const loc of opts.locales ?? []) {
    languages[loc.hreflang] = new URL(loc.path, SITE_URL).toString();
  }

  return {
    metadataBase: new URL(SITE_URL),
    title: opts.title,
    description: opts.description,
    alternates: { canonical: canonicalUrl, languages },
    robots: {
      index: true,
      follow: true,
      googleBot: { index: true, follow: true, 'max-snippet': -1, 'max-image-preview': 'large' },
    },
  };
}
```

## Hard Rules (NEVER)
1. **NEVER inject JSON-LD, `<title>`, or `<link rel="canonical">` inside a client-only `useEffect`**; emit all SEO metadata and JSON-LD synchronously in the initial server-rendered HTML response.
2. **NEVER serialize JSON-LD into `dangerouslySetInnerHTML` without `.replace(/</g, '\\u003c')`.**
3. **NEVER include structured data (`FAQPage`, `Review`, `AggregateRating`, `Price`) for content not visibly rendered to human users on that exact URL.**
4. **NEVER include tracking/session query parameters (`?utm_*`, `?ref=`, `?page=1`) in canonical URLs**, and never emit two `<link rel="canonical">` tags on the same document.
5. **NEVER stamp `lastModified: new Date()` across unchanged URLs in `sitemap.xml`** or include `noindex`, `404`, or `301`-redirecting URLs inside sitemaps.

## Verification Gate
1. Inspect live SSR HTML (`curl -s https://localhost:3000/ | rg 'rel="canonical"|application/ld\+json'`) to confirm server-rendered presence without executing client JavaScript.
2. Parse every `<script type="application/ld+json">` block with `JSON.parse()` in automated tests and assert every `@id` reference resolves to a matching node in `@graph`.
3. Validate canonical uniqueness: assert `document.querySelectorAll('link[rel="canonical"]').length === 1` and its `href` starts with `https://` and has zero `utm_` params.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
