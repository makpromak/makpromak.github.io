---
name: "purposeful-ui-motion"
description: "Build 60fps/120fps purposeful UI micro-interactions animating only compositor transform, opacity, or non-zero clip-path reveals, with fast exits (120-160ms), responsive entrances (180-240ms), tactile feedback, and strict prefers-reduced-motion support."
version: "1.0.0"
category: "03-frontend-react-nextjs"
tags: ["ui-motion", "animation", "micro-interactions", "60fps", "css-transitions", "framer-motion", "accessibility"]
globs: ["**/*.tsx", "**/*.css", "src/components/**/*.ts"]
---

# Purposeful 60fps UI Motion & Micro-Interactions

## When to Activate
- Adding transitions, enter/exit choreographies, popovers, drawers, toasts, command palettes, or tactile button states.
- Auditing sluggish, janky, or overly theatrical animations that trigger main-thread layout reflows or distract power users.
- Fixing first-frame GPU culling flashes on masked/clipped reveals or missing `prefers-reduced-motion` accessibility compliance.

## Why Default LLM Output Fails
- **Main-thread layout thrashing (`transition-all`):** LLMs routinely write `transition-all duration-300` or animate `height`, `width`, `top`, `padding`, and `box-shadow`, forcing per-frame layout and paint recalculations that drop below 30fps on mobile devices.
- **Symmetric, sluggish durations & rubbery bounce:** Applying `400–600ms` ease-in-out or exaggerated spring overshoot to dropdowns and modals makes everyday productivity tools feel underwater; exits should always be faster than entrances.
- **Zero-area frame-0 GPU culling bug:** Initializing `clip-path: circle(0% at 50% 50%)` or `inset(0 0 100% 0)` at frame 0 causes GPU compositors (Chromium/WebKit/ANGLE) to cull the empty layer entirely, causing a visible hitch or blank flash on frame 1.
- **Center-origin popovers & ignored vestibular safety:** Scaling menus from `transform-origin: center` detaches them from their trigger button, and omitting `@media (prefers-reduced-motion: reduce)` harms motion-sensitive users.

## Production Patterns

### 1. Calibrated Motion Tokens + Asymmetric Enter/Exit + Non-Zero `clip-path` Reveal
Define shared easing curves (`--ease-out-quart` for snappy entrances, `--ease-in-quad` for crisp exits), anchor popovers to their trigger origin, and keep initial `clip-path` area `>= 3%` so the GPU keeps the layer warm from frame 0.

```css
/* src/styles/motion.css */
:root {
  --ease-out-expo: cubic-bezier(0.16, 1, 0.3, 1);
  --ease-out-quart: cubic-bezier(0.25, 1, 0.5, 1);
  --ease-in-fast: cubic-bezier(0.4, 0, 1, 1);

  --dur-press: 90ms;
  --dur-exit: 140ms;
  --dur-enter: 210ms;
}

/* Tactile button press: subtle 0.98 scale, compositor-only */
.interactive-press {
  transition:
    transform var(--dur-press) var(--ease-out-quart),
    opacity var(--dur-press) linear;
}
.interactive-press:active:not(:disabled) {
  transform: scale(0.98);
}

/* Anchor-aware popover: subtle scale from 0.96 (never 0!), asymmetric enter vs exit */
.popover-surface {
  transform-origin: var(--radix-popover-content-transform-origin, top left);
}
.popover-surface[data-state="open"] {
  animation: popover-enter var(--dur-enter) var(--ease-out-expo) both;
}
.popover-surface[data-state="closed"] {
  animation: popover-exit var(--dur-exit) var(--ease-in-fast) both;
}

@keyframes popover-enter {
  from { opacity: 0; transform: translate3d(0, -4px, 0) scale(0.96); }
  to { opacity: 1; transform: translate3d(0, 0, 0) scale(1); }
}

@keyframes popover-exit {
  from { opacity: 1; transform: translate3d(0, 0, 0) scale(1); }
  to { opacity: 0; transform: translate3d(0, -2px, 0) scale(0.98); }
}

/* GPU-safe spotlight reveal: starts at 3.5% radius (NEVER 0%) so frame 0 is never culled */
.iris-reveal {
  animation: iris-expand 240ms var(--ease-out-expo) both;
}
@keyframes iris-expand {
  from { opacity: 0.01; clip-path: circle(3.5% at 50% 50%); }
  to { opacity: 1; clip-path: circle(145% at 50% 50%); }
}

/* Vestibular accessibility: replace spatial movement with quick opacity crossfade */
@media (prefers-reduced-motion: reduce) {
  .interactive-press:active:not(:disabled) {
    transform: none;
  }
  .popover-surface[data-state="open"],
  .popover-surface[data-state="closed"],
  .iris-reveal {
    animation-duration: 100ms;
    transform: none !important;
    clip-path: none !important;
  }
}
```

### 2. Interruptible Copy-Feedback Micro-Interaction (`transform` + `opacity` Swap)
Swap states cleanly within a fixed-size container so neighboring controls never shift by even `1px` and rapid repeated clicks interrupt cleanly.

```tsx
// src/components/ui/copy-command-button.tsx
'use client';

import { useEffect, useRef, useState } from 'react';

export function CopyCommandButton({ command }: { command: string }) {
  const [copied, setCopied] = useState(false);
  const timerRef = useRef<ReturnType<typeof setTimeout> | null>(null);

  useEffect(() => {
    return () => {
      if (timerRef.current) clearTimeout(timerRef.current);
    };
  }, []);

  async function handleCopy() {
    await navigator.clipboard.writeText(command);
    if (timerRef.current) clearTimeout(timerRef.current);
    setCopied(true);
    timerRef.current = setTimeout(() => setCopied(false), 1500);
  }

  return (
    <button
      type="button"
      onClick={handleCopy}
      aria-label={copied ? 'Copied command to clipboard' : 'Copy command to clipboard'}
      className="interactive-press relative inline-flex h-8 w-20 items-center justify-center overflow-hidden rounded border border-border-subtle bg-surface-raised text-xs font-medium text-ink-primary"
    >
      <span
        aria-hidden={copied}
        className={`absolute transition-[transform,opacity] duration-150 ease-out ${
          copied ? '-translate-y-2 scale-95 opacity-0' : 'translate-y-0 scale-100 opacity-100'
        }`}
      >
        Copy
      </span>
      <span
        aria-hidden={!copied}
        className={`absolute text-accent-brand transition-[transform,opacity] duration-150 ease-out ${
          copied ? 'translate-y-0 scale-100 opacity-100' : 'translate-y-2 scale-95 opacity-0'
        }`}
      >
        Copied
      </span>
    </button>
  );
}
```

## Hard Rules (NEVER)
1. **NEVER use `transition-all`** or animate layout-triggering CSS properties (`width`, `height`, `top`, `left`, `margin`, `padding`, `border-width`); restrict frame-by-frame motion to `transform`, `opacity`, and GPU-safe `clip-path`.
2. **NEVER initialize a `clip-path` animation at zero area (`circle(0%)`, `inset(0 0 100% 0)`, `polygon` with 0px bounds) or `scale(0)`**; start reveals from `>= 3%` area (and `scale(0.95–0.97)` for UI overlays) to prevent GPU layer culling flashes.
3. **NEVER make exit transitions slower than entrance transitions**; keep UI exits crisp (`120–160ms`) and entrances responsive (`180–240ms`), and keep high-frequency keyboard actions (`Cmd+K`, tab switches, list navigation) `<120ms` or instant.
4. **NEVER add scroll-jacking, rubbery spring bounce on enterprise controls, or continuous infinite idle animations** that burn battery and distract peripheral vision.
5. **NEVER ship motion styles without `@media (prefers-reduced-motion: reduce)`** or Motion's `MotionConfig reducedMotion="user"` fallback.

## Verification Gate
1. Scan for layout-thrashing wildcards: `rg "transition-all" src/` must return zero matches; replace each with explicit `transition-[transform,opacity]` or `transition-colors`.
2. Scan for zero-area frame-0 clipping bugs: `rg "circle\(0%|scale\(0\)" src/` must return zero matches.
3. Verify reduced-motion coverage: `rg "prefers-reduced-motion|reducedMotion" src/` must confirm active motion suppression across CSS and JS animation primitives.
4. Record a 4x CPU-throttled Performance trace in Chrome DevTools during overlay open/close and confirm `0` purple Layout recalculation bars mid-animation and sustained `60fps` frame times (`<= 16.6ms`).

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
