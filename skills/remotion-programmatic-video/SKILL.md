---
name: "remotion-programmatic-video"
description: "Use when building or debugging Remotion 4 programmatic React videos. Enforces frame-deterministic spring/interpolate motion, zero-flash sequence cuts, safe frame-0 GPU clipPaths, smart KPI odometers, and seam-frame QA."
version: "1.0.0"
category: "09-media-video-graphics"
tags: ["remotion", "programmatic-video", "react-video", "motion-graphics", "webgl", "video-qa"]
globs: ["**/*.tsx", "**/*.ts", "**/remotion.config.*"]
---

# Remotion 4 Programmatic Video Engineering

## When to Activate
Activate this skill whenever authoring, refactoring, or rendering JSON-driven videos, data-driven reels, explainers, or automated motion graphics with Remotion 4 (`remotion`, `@remotion/cli`, `@remotion/transitions`, `@remotion/three`). Use it to guarantee frame-exact determinism across multi-worker headless Chromium renders and eliminate visual strobing at sequence cuts.

## Why Default LLM Output Fails
1. **Non-deterministic web timers break parallel workers:** Default React code uses CSS `transition`, CSS `@keyframes`, `requestAnimationFrame`, or `setTimeout`. Remotion renders frames out of order across headless browser tabs (`--concurrency=2+`); wall-clock animations freeze, jump backward, or tear between frames.
2. **1-frame black/white flashes at sequence seams:** LLMs place transparent `<Sequence>` blocks over an empty canvas or insert accidental 1-frame gaps (`from={prevEnd + 1}`), causing jarring luminance spikes on cuts.
3. **Zero-area `clipPath` disappears on ANGLE GPU:** Writing `clipPath: circle(0% at 50% 50%)` on frame `0` under `--gl=angle` causes Chromium's GPU compositor to cull the layer texture, dropping or flickering on frame `1`.
4. **Naive regex counters corrupt technical tokens:** Blindly animating every `\d+` string turns `CVE-2026-3104`, `v4.12.0`, or `2026` into nonsensical rolling numbers (`CVE-0812-1240`).

## Production Patterns

### 1. Frame-Deterministic Motion, Safe Frame-0 `clipPath`, and Zero-Flash Backdrop
Drive every visual property purely as `f(frame, fps)`. Anchor a persistent opaque backdrop outside `<Series>` so `gap = 0` cuts never expose transparent alpha, and floor `clipPath` radii at `>= 3%` on frame `0`.

```tsx
import React from 'react';
import { AbsoluteFill, Series, interpolate, spring, useCurrentFrame, useVideoConfig } from 'remotion';

export interface SceneSpec {
  id: string;
  durationInFrames: number;
  headline: string;
  metricLabel: string;
}

export const IrisSceneCard: React.FC<{ headline: string; metricLabel: string }> = ({
  headline,
  metricLabel,
}) => {
  const frame = useCurrentFrame();
  const { fps } = useVideoConfig();

  const reveal = spring({
    frame,
    fps,
    config: { damping: 200, stiffness: 140, mass: 0.9 },
  });

  // Never start below 3% radius under --gl=angle to prevent GPU layer culling on frame 0
  const radiusPct = interpolate(reveal, [0, 1], [3, 145], {
    extrapolateLeft: 'clamp',
    extrapolateRight: 'clamp',
  });
  const translateY = interpolate(frame, [0, 18], [24, 0], {
    extrapolateLeft: 'clamp',
    extrapolateRight: 'clamp',
  });

  return (
    <AbsoluteFill
      style={{
        backgroundColor: '#12141A',
        clipPath: `circle(${radiusPct.toFixed(2)}% at 50% 50%)`,
        justifyContent: 'center',
        padding: '96px',
      }}
    >
      <div style={{ transform: `translate3d(0, ${translateY.toFixed(2)}px, 0)` }}>
        <div style={{ fontSize: 64, fontWeight: 700, color: '#F5F7FA' }}>{headline}</div>
        <div style={{ fontSize: 96, fontWeight: 800, color: '#6EE7B7', fontVariantNumeric: 'tabular-nums' }}>
          {metricLabel}
        </div>
      </div>
    </AbsoluteFill>
  );
};

export const MasterTimeline: React.FC<{ scenes: SceneSpec[] }> = ({ scenes }) => {
  const { fps } = useVideoConfig();
  return (
    <AbsoluteFill style={{ backgroundColor: '#0B0D12' }}>
      <Series>
        {scenes.map((scene) => {
          // Rule E12: standalone full-frame shots without persistent anchor must hold >= 5.0s
          const safeDuration = Math.max(scene.durationInFrames, Math.round(5 * fps));
          return (
            <Series.Sequence key={scene.id} durationInFrames={safeDuration} premountFor={Math.round(0.5 * fps)}>
              <IrisSceneCard headline={scene.headline} metricLabel={scene.metricLabel} />
            </Series.Sequence>
          );
        })}
      </Series>
    </AbsoluteFill>
  );
};
```

### 2. Domain-Safe KPI Odometer & Seam-Frame Post-Render QA
Preserve semantic versions (`v4.12.0`), CVE IDs (`CVE-2026-3104`), and calendar years (`1990..2099`) verbatim while smoothly interpolating genuine KPI magnitudes. After rendering, inspect exact cut-seam frames (`cut - 1`, `cut`, `cut + 1`) and a contact sheet.

```ts
import { interpolate } from 'remotion';

const LITERAL_TOKEN_RE = /^(?:CVE-\d{4}-\d+|v?\d+\.\d+(?:\.\d+)+|(?:19|20)\d{2}(?:-(?:19|20)\d{2})?)$/i;
const KPI_NUMBER_RE = /^([+$€£]?)(\d[\d,]*)(?:\.(\d+))?(%|x|ms|s|k|M|B)?$/;

export function formatSmartOdometer(rawToken: string, frame: number, durationFrames = 24): string {
  const trimmed = rawToken.trim();
  if (LITERAL_TOKEN_RE.test(trimmed)) return trimmed;

  const match = trimmed.match(KPI_NUMBER_RE);
  if (!match) return trimmed;

  const [, prefix = '', intPart, decPart, suffix = ''] = match;
  const target = Number(`${intPart.replace(/,/g, '')}${decPart ? `.${decPart}` : ''}`);
  const progress = interpolate(frame, [0, durationFrames], [0.15, 1], {
    extrapolateLeft: 'clamp',
    extrapolateRight: 'clamp',
  });
  const current = target * progress;
  const decimals = decPart ? decPart.length : 0;
  const formatted = current.toLocaleString('en-US', {
    minimumFractionDigits: decimals,
    maximumFractionDigits: decimals,
  });
  return `${prefix}${formatted}${suffix}`;
}
```

```bash
# Post-render contact-sheet & black-flash seam verification
ffmpeg -v error -i out/master.mp4 -vf "blackdetect=d=0.03:pix_th=0.08" -f null -
ffmpeg -y -i out/master.mp4 -vf "fps=2,scale=360:-1,tile=6x5" -frames:v 1 out/qa-contact-sheet.jpg
```

## Hard Rules (NEVER)
- **NEVER** use CSS `transition`, CSS `animation`, `setTimeout`, `setInterval`, or `Math.random()` inside Remotion components (use Remotion's seeded `random('seed')` and `useCurrentFrame()`).
- **NEVER** call `interpolate()` on unbounded frame inputs without explicit `{ extrapolateLeft: 'clamp', extrapolateRight: 'clamp' }`.
- **NEVER** pass `--crf` alongside `--hardware-acceleration=if-possible` in `remotion render` — use `--video-bitrate=12M --gl=angle` so Apple Media Engine stays engaged.
- **NEVER** render `clipPath` with `0%` area on frame `0` (`circle(0%)` or `inset(50% 50% 50% 50%)`).
- **NEVER** mount native HTML `<video>` or `<audio>` tags; always use `<OffthreadVideo>` and `<Audio>` from `remotion` for frame-accurate decoding.

## Verification Gate
1. Grep composition source to confirm zero occurrences of `transition:`, `@keyframes`, `setTimeout`, or raw `<video` tags.
2. Verify all `Series.Sequence` / `Sequence` offsets sum continuously (`gap = 0`) over a persistent non-transparent root `<AbsoluteFill>` and pass `premountFor` to preload assets before cuts.
3. Run `blackdetect` on the rendered `.mp4` and visually inspect `qa-contact-sheet.jpg` plus exact cut boundary frames (`cutFrame - 1`, `cutFrame`, `cutFrame + 1`) to confirm zero flashes, zero clipped faces, and intact version/year strings.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
