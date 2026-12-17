---
name: "og-social-cards-metadata"
description: "Ship high-CTR 1200x630 OpenGraph and X summary_large_image unfurls across Telegram, Slack, Discord, LinkedIn, and iMessage using absolute HTTPS image URLs, fast cached Edge ImageResponse Satori cards, and bot user-agent verification."
version: "1.0.0"
category: "04-seo-geo-growth"
tags: ["opengraph", "social-cards", "twitter-cards", "satori", "imageresponse", "seo-metadata", "telegram-preview"]
globs: ["app/**/opengraph-image.*", "app/api/og/**/route.tsx", "app/**/layout.tsx", "app/**/page.tsx"]
---

# High-CTR OpenGraph & Dynamic Social Cards (`1200x630`)

## When to Activate
- Configuring link previews (unfurls) for websites, blog posts, changelogs, docs, or user-shared artifacts across X/Twitter, Telegram, Slack, Discord, LinkedIn, WhatsApp, and iMessage.
- Building dynamic `1200x630` social card generators using `next/og` (`ImageResponse` / Satori).
- Debugging blank, cropped, broken, or stale social previews when pasting links into chat apps.

## Why Default LLM Output Fails
- **Relative `/og.png` URLs:** LLMs often output `<meta property="og:image" content="/og.png" />` or leave `metadataBase` unset (defaulting to `http://localhost:3000` during build). X, Telegram, Slack, and LinkedIn crawlers strictly require absolute `https://` image URLs and silently drop relative paths.
- **Unsupported CSS inside `ImageResponse` (Satori):** Models write CSS Grid (`display: 'grid'`), Tailwind responsive breakpoints, or multi-child `<div>` blocks without explicit `display: 'flex'`, crashing Satori at runtime with a `500` error that turns every shared link blank.
- **Uncached, oversized (`>1MB`), slow (`>2.5s`) dynamic OG routes:** Unfurl bots enforce aggressive `2–3s` timeouts, and WhatsApp ignores images larger than `~300–600KB`. Fetching live uncached DB rows + full 2MB CJK fonts on every bot hit causes intermittent empty cards.
- **Tiny illegible typography:** Reusing desktop webpage screenshots with `18px` font renders completely unreadable inside a `320px`-wide mobile Telegram or Slack chat bubble.

## Production Patterns

### 1. Lossless Absolute HTTPS OpenGraph + X `summary_large_image` Metadata Helper
Centralize `metadataBase` and emit complete `og:image`, `og:image:width`, `og:image:height`, `og:image:alt`, `og:image:type`, and `twitter:card` tags guaranteed to resolve to absolute `https://` URLs.

```ts
// src/lib/seo/social-metadata.ts
import type { Metadata } from 'next';

const PUBLIC_ORIGIN = process.env.NEXT_PUBLIC_SITE_URL ?? 'https://acme.dev';

export function buildSocialMetadata(opts: {
  path: string;
  title: string;
  description: string;
  eyebrow?: string;
}): Metadata {
  const pageUrl = new URL(opts.path, PUBLIC_ORIGIN).toString();
  const ogUrl = new URL('/api/og', PUBLIC_ORIGIN);
  ogUrl.searchParams.set('title', opts.title.slice(0, 90));
  if (opts.eyebrow) ogUrl.searchParams.set('eyebrow', opts.eyebrow.slice(0, 36));

  const absoluteImageUrl = ogUrl.toString(); // Strictly https://... — never relative!

  return {
    metadataBase: new URL(PUBLIC_ORIGIN),
    title: opts.title,
    description: opts.description,
    openGraph: {
      type: 'website',
      url: pageUrl,
      siteName: 'Acme Platform',
      title: opts.title,
      description: opts.description,
      images: [
        {
          url: absoluteImageUrl,
          secureUrl: absoluteImageUrl,
          width: 1200,
          height: 630,
          alt: `${opts.title} — Acme Platform`,
          type: 'image/png',
        },
      ],
    },
    twitter: {
      card: 'summary_large_image',
      site: '@acmedev',
      title: opts.title,
      description: opts.description,
      images: [absoluteImageUrl],
    },
  };
}
```

### 2. Satori-Safe, Edge-Cached `1200x630` Dynamic `ImageResponse` Route (`<400ms`)
Use explicit `display: 'flex'` on every container with `>1` child, enforce a `64px` safe inset against platform corner rounding, size headlines at `56–68px` for mobile readability, and attach immutable CDN `Cache-Control` headers.

```tsx
// app/api/og/route.tsx
import { ImageResponse } from 'next/og';
import type { NextRequest } from 'next/server';

export const runtime = 'edge';

const fontSemiBoldPromise = fetch(
  new URL('./Geist-SemiBold-Latin.ttf', import.meta.url),
).then((res) => res.arrayBuffer());

export async function GET(req: NextRequest) {
  const { searchParams } = new URL(req.url);
  const title = (searchParams.get('title') ?? 'Production AI Agent Guardrails').slice(0, 90);
  const eyebrow = (searchParams.get('eyebrow') ?? 'OPEN SOURCE · v1.0').slice(0, 36);
  const fontData = await fontSemiBoldPromise;

  return new ImageResponse(
    (
      <div
        style={{
          width: '1200px',
          height: '630px',
          display: 'flex',
          flexDirection: 'column',
          justifyContent: 'space-between',
          padding: '64px 72px',
          backgroundColor: '#0f1115',
          color: '#f4f5f8',
          border: '1px solid #262a33',
          fontFamily: 'Geist',
        }}
      >
        <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between' }}>
          <span style={{ fontSize: '22px', letterSpacing: '0.12em', textTransform: 'uppercase', color: '#97dbd1' }}>
            {eyebrow}
          </span>
          <span style={{ fontSize: '24px', color: '#8b92a2' }}>acme.dev</span>
        </div>

        <div style={{ display: 'flex', flexDirection: 'column', maxWidth: '980px' }}>
          <div style={{ fontSize: title.length > 55 ? '54px' : '66px', lineHeight: 1.12, letterSpacing: '-0.03em', fontWeight: 600 }}>
            {title}
          </div>
        </div>

        <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', borderTop: '1px solid #262a33', paddingTop: '24px', fontSize: '24px', color: '#a3aab8' }}>
          <span>Zero-waterfall Next.js · Postgres · GEO</span>
          <span style={{ color: '#f4f5f8' }}>MIT License →</span>
        </div>
      </div>
    ),
    {
      width: 1200,
      height: 630,
      fonts: [{ name: 'Geist', data: fontData, style: 'normal', weight: 600 }],
      headers: {
        'Cache-Control': 'public, max-age=86400, s-maxage=604800, stale-while-revalidate=86400',
      },
    },
  );
}
```

## Hard Rules (NEVER)
1. **NEVER emit relative `og:image` or `twitter:image` paths (`/og.png`) or allow `http://localhost` to leak into production `metadataBase`**; every social image URL must be an absolute `https://` URI.
2. **NEVER use `display: 'grid'` or multi-child `<div>` elements without `display: 'flex'` inside `ImageResponse` (Satori)**, and never pass `.woff2` files to Satori (`ImageResponse` requires `.ttf`, `.otf`, or `.woff`).
3. **NEVER serve OG images behind authentication cookies, bot-challenge WAF rules, or slow (`>1.5s`) uncached endpoints**, and keep payload size `< 300KB` so WhatsApp and mobile unfurlers never drop the preview.
4. **NEVER set card headline text smaller than `48px` on a `1200x630` canvas** or place critical text within `48px` of outer edges where chat apps crop or overlay badges.

## Verification Gate
1. Emulate real unfurl crawlers against the HTML page:
   `curl -s -A "Twitterbot/1.0" https://localhost:3000/ | rg 'og:image|twitter:card|twitter:image'`
   and verify `twitter:card` is `summary_large_image` and `og:image` begins with `https://`.
2. Fetch the resolved `og:image` URL directly with `curl -sI -A "TelegramBot (like TwitterBot)" "<og_image_url>"` and confirm `HTTP 200`, `content-type: image/png`, `content-length < 307200`, `Cache-Control: public`, and TTFB `< 500ms`.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
