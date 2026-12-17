---
name: "headless-chrome-cdp-extraction"
description: "Use when capturing pixel-accurate headless Chrome or Playwright CDP screenshots, DOM bounding boxes, or structured web data. Enforces zoomed media box projection, font/network readiness gates, non-destructive banner hiding, and polite concurrency."
version: "1.0.0"
category: "09-media-video-graphics"
tags: ["playwright", "chrome-cdp", "headless-browser", "visual-harvesting", "bounding-box", "web-extraction"]
globs: ["**/*.ts", "**/*.mjs", "**/*.js"]
---

# Pixel-Accurate Headless Chrome & CDP Visual Harvesting

## When to Activate
Activate this skill when capturing production screenshots, DOM element bounding boxes (`getBoundingClientRect`), computed typography/token evidence, or structured web artifacts via Playwright or Chrome DevTools Protocol (CDP) — especially when projecting DOM callout highlights onto zoomed video or canvas compositions.

## Why Default LLM Output Fails
1. **Callout box drift under `cover`/`contain` & camera zoom:** LLMs use raw `getBoundingClientRect()` pixel coordinates directly on a `1920x1080` video stage without accounting for `object-fit` scaling, crop offsets, or camera pan/zoom transforms, causing highlight rings to miss the target button or headline by 40–200px.
2. **FOUT font fallback & skeleton screenshots:** Capturing immediately after `page.goto(url)` before `document.fonts.ready` and lazy `<img>` decode finishes records system fallback fonts and half-loaded gray shimmer boxes.
3. **`networkidle` hangs & cookie-banner pollution:** Unbounded `waitUntil: 'networkidle'` times out on pages with WebSockets, SSE, or analytics beacons, while GDPR modals and Intercom bubbles obscure 35% of the viewport.
4. **Destructive DOM deletion breaks SPAs:** Calling `el.remove()` on React-owned nodes triggers hydration crashes; hiding intrusive fixed overlays via injected CSS preserves React fiber integrity.

## Production Patterns

### 1. Visual Readiness Gate, Non-Destructive Overlay Hiding & Bounding-Box Harvest
Wait for `domcontentloaded`, bounded network quietude, webfont settlement (`document.fonts.ready`), and visible image decoding. Suppress sticky cookie/chat overlays via injected CSS and return SHA-256 provenance alongside exact viewport-space bounding boxes.

```ts
import crypto from 'node:crypto';
import { type BrowserContext, type Page } from 'playwright';

export interface DomBox {
  selector: string;
  x: number;
  y: number;
  width: number;
  height: number;
  text: string;
}

const CLEAN_VIEWPORT_CSS = `
  *, *::before, *::after {
    animation-play-state: paused !important;
    transition-duration: 0s !important;
    caret-color: transparent !important;
  }
  [id*="cookie" i], [class*="cookie-banner" i], [class*="consent" i],
  [id*="intercom" i], [class*="crisp-client" i], [aria-label*="cookie" i] {
    visibility: hidden !important;
    pointer-events: none !important;
  }
`;

export async function harvestVisualEvidence(
  context: BrowserContext,
  url: string,
  selectors: string[],
) {
  const page: Page = await context.newPage();
  try {
    await page.setViewportSize({ width: 1440, height: 900 });
    await page.goto(url, { waitUntil: 'domcontentloaded', timeout: 25_000 });
    // Bounded network settle so WebSockets/SSE never hang the harvester
    await page.waitForLoadState('networkidle', { timeout: 4_500 }).catch(() => undefined);
    await page.addStyleTag({ content: CLEAN_VIEWPORT_CSS });

    await page.evaluate(async () => {
      await document.fonts.ready;
      const imgs = Array.from(document.querySelectorAll('img')).filter((img) => {
        const r = img.getBoundingClientRect();
        return r.bottom > 0 && r.top < window.innerHeight;
      });
      await Promise.allSettled(imgs.map((img) => img.decode()));
    });

    const boxes: DomBox[] = await page.evaluate((sels) => {
      return sels.flatMap((selector) => {
        const el = document.querySelector(selector);
        if (!el) return [];
        const r = el.getBoundingClientRect();
        if (r.width < 2 || r.height < 2) return [];
        return [{
          selector,
          x: Math.round(r.x * 100) / 100,
          y: Math.round(r.y * 100) / 100,
          width: Math.round(r.width * 100) / 100,
          height: Math.round(r.height * 100) / 100,
          text: (el.textContent || '').trim().slice(0, 140),
        }];
      });
    }, selectors);

    const pngBuffer = await page.screenshot({ type: 'png', fullPage: false });
    const sha256 = crypto.createHash('sha256').update(pngBuffer).digest('hex');

    return {
      url,
      capturedAt: new Date().toISOString(),
      viewport: { width: 1440, height: 900 },
      sha256,
      boxes,
      pngBuffer,
    };
  } finally {
    await page.close();
  }
}
```

### 2. Zero-Drift Coordinate Projection Under `cover`/`contain` & Camera Zoom
Project captured DOM coordinates from source viewport dimensions (`srcW x srcH`) onto any target canvas/video stage (`dstW x dstH`) accounting for `fit` mode and camera zoom anchored at `(originX, originY)`.

```ts
export interface StageTransform {
  srcW: number;
  srcH: number;
  dstW: number;
  dstH: number;
  fit: 'contain' | 'cover';
  zoom?: number;      // e.g. 1.35
  originX?: number;   // 0..1 normalized stage anchor (default 0.5)
  originY?: number;   // 0..1 normalized stage anchor (default 0.5)
}

export function projectDomBoxToCanvas(
  box: { x: number; y: number; width: number; height: number },
  t: StageTransform,
) {
  const baseScale =
    t.fit === 'cover'
      ? Math.max(t.dstW / t.srcW, t.dstH / t.srcH)
      : Math.min(t.dstW / t.srcW, t.dstH / t.srcH);

  const fittedW = t.srcW * baseScale;
  const fittedH = t.srcH * baseScale;
  const offsetX = (t.dstW - fittedW) / 2;
  const offsetY = (t.dstH - fittedH) / 2;

  const stageX = offsetX + box.x * baseScale;
  const stageY = offsetY + box.y * baseScale;
  const stageW = box.width * baseScale;
  const stageH = box.height * baseScale;

  const zoom = t.zoom ?? 1;
  const pivX = (t.originX ?? 0.5) * t.dstW;
  const pivY = (t.originY ?? 0.5) * t.dstH;

  return {
    x: pivX + (stageX - pivX) * zoom,
    y: pivY + (stageY - pivY) * zoom,
    width: stageW * zoom,
    height: stageH * zoom,
  };
}
```

## Hard Rules (NEVER)
- **NEVER** bypass or automate around CAPTCHAs, proof-of-work challenges, bot-verification gates, paywalls, or access controls; immediately stop and report blocked origins.
- **NEVER** overlay raw `getBoundingClientRect()` coordinates onto a resized, cropped, or zoomed video frame without running `projectDomBoxToCanvas` using the exact capture `viewport` dimensions.
- **NEVER** use unbounded `waitUntil: 'networkidle'` without a short fallback timeout (`<= 5s`); modern apps hold persistent telemetry/WebSocket connections open indefinitely.
- **NEVER** block first-party stylesheets or font files during visual harvesting (only abort known third-party ad/beacon domains if needed).
- **NEVER** run unbounded `Promise.all(urls.map(...))` browser tabs; cap concurrency (`2..4` pages per browser instance) with polite per-host pacing and `finally { await page.close(); }` cleanup.

## Verification Gate
1. Confirm every harvested artifact stores `{ url, capturedAt, viewport, sha256, boxes }` so downstream video/UI consumers never hardcode stale viewport assumptions.
2. Render a debug overlay drawing projected rectangles onto the final stage frame at both `zoom = 1.0` and `zoom = 1.4` and verify `<= 1px` alignment with target DOM edges.
3. Verify zero leaked Chromium zombie processes remain after forced timeout or navigation error paths.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
