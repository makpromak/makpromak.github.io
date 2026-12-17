---
name: "svg-canvas-dataviz-engineering"
description: "Use when building SVG or HTML5 Canvas charts, interactive dashboards, or animated infographics. Enforces HiDPI devicePixelRatio canvas scaling, ResizeObserver responsiveness, pathLength=1 choreography, tabular-nums axes, clamped tooltips, and WCAG fallbacks."
version: "1.0.0"
category: "09-media-video-graphics"
tags: ["dataviz", "svg", "html5-canvas", "charts", "accessibility", "hidpi"]
globs: ["**/*.tsx", "**/*.ts", "**/*.css"]
---

# High-Precision SVG & HTML5 Canvas Data Visualization

## When to Activate
Activate this skill when engineering custom SVG or HTML5 Canvas charts, financial sparklines, telemetry timelines, KPI gauges, or animated data visualizations where crisp Retina rendering, responsive resizing, zero-jitter labels, and WCAG accessibility are required.

## Why Default LLM Output Fails
1. **Blurry 1x Canvas on Retina displays:** Setting `<canvas width={600} height={300}>` without scaling the backing buffer by `window.devicePixelRatio` produces muddy, upscaled lines and unreadable text on 2x/3x screens.
2. **Brittle `getTotalLength()` SVG animations:** Querying `pathRef.current.getTotalLength()` in `useEffect` causes SSR hydration flashes and layout thrashing when native SVG `pathLength="1"` solves stroke animation declaratively.
3. **Jittering proportional digits & clipped tooltips:** Rendering live Scrub/hover numbers without `font-variant-numeric: tabular-nums` makes axis labels and callouts vibrate horizontally, while naive `left: cursorX` tooltips overflow off the right container edge.
4. **Screen-reader black holes:** Bare `<svg>` or `<canvas>` nodes without `role="img"`, `aria-labelledby`, and a structured `<table>` fallback hide all quantitative meaning from keyboard and assistive-tech users.

## Production Patterns

### 1. HiDPI `ResizeObserver` Canvas Backing-Store Scaling
Drive canvas dimensions from a `ResizeObserver` on the wrapper container, multiply backing-store pixels by `Math.min(devicePixelRatio, 2)`, and reset `ctx.setTransform(dpr, 0, 0, dpr, 0, 0)` before every draw pass so drawing logic stays in clean CSS pixels.

```tsx
import React, { useEffect, useRef } from 'react';

export interface TimePoint { ts: number; value: number; }

export function HiDpiAreaCanvas({ series, stroke = '#34D399' }: { series: TimePoint[]; stroke?: string }) {
  const wrapRef = useRef<HTMLDivElement>(null);
  const canvasRef = useRef<HTMLCanvasElement>(null);

  useEffect(() => {
    const wrap = wrapRef.current;
    const canvas = canvasRef.current;
    if (!wrap || !canvas || series.length < 2) return;

    const draw = (cssWidth: number, cssHeight: number) => {
      if (cssWidth <= 0 || cssHeight <= 0) return;
      const dpr = Math.min(window.devicePixelRatio || 1, 2);
      canvas.width = Math.round(cssWidth * dpr);
      canvas.height = Math.round(cssHeight * dpr);
      canvas.style.width = `${cssWidth}px`;
      canvas.style.height = `${cssHeight}px`;

      const ctx = canvas.getContext('2d');
      if (!ctx) return;
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
      ctx.clearRect(0, 0, cssWidth, cssHeight);

      const vals = series.map((d) => d.value);
      const min = Math.min(...vals);
      const max = Math.max(...vals);
      const span = Math.max(max - min, 1e-6);
      const pad = 12;

      ctx.beginPath();
      series.forEach((pt, idx) => {
        const x = pad + (idx / (series.length - 1)) * (cssWidth - pad * 2);
        const y = cssHeight - pad - ((pt.value - min) / span) * (cssHeight - pad * 2);
        if (idx === 0) ctx.moveTo(x, y);
        else ctx.lineTo(x, y);
      });
      ctx.strokeStyle = stroke;
      ctx.lineWidth = 2;
      ctx.lineJoin = 'round';
      ctx.lineCap = 'round';
      ctx.stroke();
    };

    const ro = new ResizeObserver(([entry]) => {
      if (entry) draw(entry.contentRect.width, entry.contentRect.height);
    });
    ro.observe(wrap);
    return () => ro.disconnect();
  }, [series, stroke]);

  return (
    <div ref={wrapRef} style={{ width: '100%', height: 240, position: 'relative' }}>
      <canvas ref={canvasRef} aria-hidden="true" />
    </div>
  );
}
```

### 2. SSR-Safe `pathLength="1"` SVG Chart, Viewport-Clamped Tooltip & Accessible Fallback
Use `pathLength={1}` so `strokeDasharray="1"` and `strokeDashoffset={1 - progress}` work identically regardless of curve geometry, clamp tooltip coordinates within container bounds, and expose an accessible semantic summary + screen-reader table.

```tsx
import React from 'react';

export function clampTooltipPosition(
  anchorX: number,
  anchorY: number,
  containerW: number,
  tooltipW = 168,
  tooltipH = 56,
  gutter = 10,
) {
  const preferLeft = anchorX + gutter + tooltipW > containerW - gutter;
  const rawX = preferLeft ? anchorX - tooltipW - gutter : anchorX + gutter;
  const x = Math.min(Math.max(rawX, gutter), Math.max(gutter, containerW - tooltipW - gutter));
  const y = Math.max(gutter, anchorY - tooltipH - gutter);
  return { x, y };
}

export interface TrendSvgProps {
  id: string;
  title: string;
  summary: string;
  pathD: string;
  progress: number; // 0..1 clamped
  rows: Array<{ label: string; formattedValue: string }>;
}

export function AccessibleTrendSvg({ id, title, summary, pathD, progress, rows }: TrendSvgProps) {
  const clamped = Math.min(1, Math.max(0, progress));
  return (
    <figure style={{ margin: 0, fontVariantNumeric: 'tabular-nums lining-nums' }}>
      <svg
        role="img"
        aria-labelledby={`${id}-title ${id}-desc`}
        viewBox="0 0 640 240"
        style={{ width: '100%', height: 'auto', overflow: 'visible' }}
      >
        <title id={`${id}-title`}>{title}</title>
        <desc id={`${id}-desc`}>{summary}</desc>
        <path
          d={pathD}
          fill="none"
          stroke="#60A5FA"
          strokeWidth={2.5}
          strokeLinecap="round"
          pathLength={1}
          strokeDasharray={1}
          strokeDashoffset={1 - clamped}
        />
      </svg>
      <table className="sr-only">
        <caption>{title}</caption>
        <thead>
          <tr><th scope="col">Period</th><th scope="col">Value</th></tr>
        </thead>
        <tbody>
          {rows.map((r) => (
            <tr key={r.label}><td>{r.label}</td><td>{r.formattedValue}</td></tr>
          ))}
        </tbody>
      </table>
    </figure>
  );
}
```

## Hard Rules (NEVER)
- **NEVER** draw onto an HTML5 `<canvas>` without scaling its backing store by `devicePixelRatio` and resetting `ctx.setTransform(dpr, 0, 0, dpr, 0, 0)` (avoid cumulative `ctx.scale(dpr, dpr)` across redraws!).
- **NEVER** mount > 2,500 individual interactive SVG DOM nodes (`<circle>`, `<rect>`) in a single chart; switch dense scatter/candlestick layers to HiDPI Canvas with an SVG annotation overlay.
- **NEVER** render numeric axes, percentages, currencies, or live hover counters without `font-variant-numeric: tabular-nums`.
- **NEVER** rely on `window.addEventListener('resize', ...)` alone for chart sizing; use `ResizeObserver` so sidebar collapses and CSS Grid shifts resize charts immediately.
- **NEVER** encode multi-series meaning by color alone; pair distinct colors with stroke dash patterns, point glyphs, or direct end-of-line labels and maintain `>= 3:1` non-text contrast (WCAG 1.4.11).

## Verification Gate
1. Inspect rendered `<canvas>` on a `2x` HiDPI display and confirm `canvas.width === Math.round(clientWidth * 2)` with zero cumulative scale drift across 5 container resize cycles.
2. Scrub hover tooltips to the extreme left, right, and top data points (`index 0` and `index N-1`) and verify zero horizontal scrollbars or clipped tooltip edges.
3. Audit the chart with a screen reader or accessibility tree inspector to confirm `<svg role="img">` resolves both its accessible name (`<title>`) and quantitative table fallback.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
