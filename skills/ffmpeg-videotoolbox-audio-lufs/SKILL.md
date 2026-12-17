---
name: "ffmpeg-videotoolbox-audio-lufs"
description: "Use when encoding video, mastering audio, or orchestrating FFmpeg and Remotion renders on Apple Silicon. Enforces h264_videotoolbox hardware flags, live CPU/GPU concurrency scaling, 2-pass linear -14 LUFS loudnorm, and 40ms qsin micro-fades."
version: "1.0.0"
category: "09-media-video-graphics"
tags: ["ffmpeg", "videotoolbox", "apple-silicon", "ebu-r128", "lufs", "audio-mastering"]
globs: ["**/*.sh", "**/*.mjs", "**/*.ts", "**/*.py"]
---

# Hardware-Accelerated FFmpeg & EBU R128 Audio Mastering

## When to Activate
Activate this skill whenever encoding H.264/HEVC deliverables on Apple Silicon, orchestrating batch `ffmpeg` or `remotion render` pipelines, splicing dialogue cuts, or mastering spoken-word/music audio to broadcast and streaming loudness targets (`-14.0 LUFS`, `-1.5 dBTP`).

## Why Default LLM Output Fails
1. **Software CPU encoding burns cores and 4x wall time:** Default tutorials emit `-c:v libx264 -crf 18 -preset slow`, pegging all performance cores at 100% while Apple Silicon's dedicated VideoToolbox Media Engine sits at 0%.
2. **Remotion `--crf` silently kills hardware acceleration:** Passing `--crf=18` with `--hardware-acceleration=if-possible` forces Remotion 4 off VideoToolbox back onto CPU `libx264` because hardware encoders require bitrate/quality targets (`--video-bitrate=12M`), not x264 CRF.
3. **Single-pass `loudnorm` pumps dynamic range:** Running ` ffmpeg -af loudnorm=I=-14:TP=-1.5:LRA=11` in one pass engages an aggressive dynamic limiter/AGC that swells background room noise during pauses and crushes vocal transients.
4. **Hard audio cuts produce DC/zero-crossing clicks:** Concatenating trimmed speech segments without micro-fades leaves waveform discontinuities audible as sharp pops on headphones.

## Production Patterns

### 1. Live Apple Silicon CPU/GPU Auto-Turbo Profile Selector
Before launching any FFmpeg or Remotion job, sample live CPU load (`vm.loadavg / hw.ncpu`), live Apple GPU `IOAccelerator` utilization, and sibling render processes. Select **Auto-Turbo** when idle or fall back to **E-Core Background** so parallel tasks never thermally throttle the machine.

```bash
#!/usr/bin/env bash
set -euo pipefail

select_apple_render_profile() {
  local ncpu load1 cpu_pct gpu_pct active_renders
  ncpu="$(sysctl -n hw.ncpu)"
  load1="$(sysctl -n vm.loadavg | awk '{print $2}')"
  cpu_pct="$(awk -v l="$load1" -v n="$ncpu" 'BEGIN { printf "%.0f", (l / n) * 100 }')"

  gpu_pct="$(ioreg -r -d 1 -c IOAccelerator 2>/dev/null \
    | grep -Eo '"Device Utilization %"=([0-9]+)' \
    | head -n1 | grep -Eo '[0-9]+' || echo 0)"

  active_renders="$(ps -eo pid,args | grep -E 'remotion.*render|mlx_whisper|ffmpeg .* -i ' \
    | grep -vE 'grep|@remotion/compositor' | wc -l | tr -d ' ')"

  if (( active_renders == 0 && cpu_pct < 45 && gpu_pct < 50 )); then
    export TASK_WRAPPER="taskpolicy -c utility nice -n 10"
    export REMOTION_CONCURRENCY=2
    export FFMPEG_THREADS=4
  elif (( active_renders >= 2 || cpu_pct > 75 )); then
    export TASK_WRAPPER="taskpolicy -b nice -n 20"
    export REMOTION_CONCURRENCY=1
    export FFMPEG_THREADS=1
  else
    export TASK_WRAPPER="taskpolicy -b nice -n 20"
    export REMOTION_CONCURRENCY=1
    export FFMPEG_THREADS=2
  fi
}

# Example Remotion 4 hardware render (NEVER pass --crf with hardware acceleration!)
render_remotion_hw() {
  local comp_id="$1" out_mp4="$2"
  select_apple_render_profile
  $TASK_WRAPPER npx remotion render "$comp_id" "$out_mp4" \
    --hardware-acceleration=if-possible \
    --video-bitrate=12M \
    --gl=angle \
    --concurrency="$REMOTION_CONCURRENCY"
}
```

### 2. Two-Pass Linear EBU R128 (`-14 LUFS`) + 40ms `qsin` Micro-Fades + `h264_videotoolbox`
Measure exact integrated loudness in Pass 1, then apply a pure linear gain shift (`linear=true`) with quarter-sine `40ms` (`0.04s`) boundary micro-fades and Rec.709 color-tagged `h264_videotoolbox` encoding in Pass 2.

```mjs
import { spawnSync } from 'node:child_process';

export function measureEbuR128Stats(inputPath) {
  const res = spawnSync(
    'ffmpeg',
    ['-hide_banner', '-nostats', '-i', inputPath, '-af', 'loudnorm=I=-14:TP=-1.5:LRA=11:print_format=json', '-f', 'null', '-'],
    { encoding: 'utf8' },
  );
  if (res.status !== 0) throw new Error(`FFmpeg loudnorm pass 1 failed: ${res.stderr}`);
  const jsonMatch = res.stderr.match(/\{\s*"input_i"[\s\S]*?\}/);
  if (!jsonMatch) throw new Error('Unable to parse loudnorm JSON block from FFmpeg stderr');
  return JSON.parse(jsonMatch[0]);
}

export function masterVideoHardwareLufs(inputPath, outputPath, durationSec, threads = 4) {
  const stats = measureEbuR128Stats(inputPath);
  const pass2 = spawnSync('ffmpeg', buildPass2FfmpegArgs(inputPath, outputPath, durationSec, stats, threads), {
    encoding: 'utf8',
  });
  if (pass2.status !== 0) throw new Error(`FFmpeg VideoToolbox pass 2 failed: ${pass2.stderr}`);
}

export function buildPass2FfmpegArgs(inputPath, outputPath, durationSec, stats, threads = 4) {
  const fadeOutStart = Math.max(0, durationSec - 0.04).toFixed(3);
  const audioFilter = [
    'afade=t=in:st=0:d=0.04:curve=qsin',
    `afade=t=out:st=${fadeOutStart}:d=0.04:curve=qsin`,
    `loudnorm=I=-14:TP=-1.5:LRA=11:measured_I=${stats.input_i}:measured_TP=${stats.input_tp}:measured_LRA=${stats.input_lra}:measured_thresh=${stats.input_thresh}:offset=${stats.target_offset}:linear=true:print_format=summary`,
    'aresample=48000',
  ].join(',');

  return [
    '-y', '-threads', String(threads), '-i', inputPath,
    '-af', audioFilter,
    '-c:v', 'h264_videotoolbox', '-q:v', '68', '-profile:v', 'high',
    '-pix_fmt', 'yuv420p',
    '-colorspace', 'bt709', '-color_primaries', 'bt709', '-color_trc', 'bt709',
    '-c:a', 'aac', '-b:a', '192k', '-ar', '48000',
    '-movflags', '+faststart',
    outputPath,
  ];
}
```

## Hard Rules (NEVER)
- **NEVER** combine `--crf` with `--hardware-acceleration` in Remotion CLI commands; always specify `--video-bitrate=12M` (or target bitrate) instead.
- **NEVER** use single-pass `loudnorm` without `measured_I` and `linear=true` on clean dialogue or mixed music masters.
- **NEVER** omit `-pix_fmt yuv420p` and explicit `bt709` color metadata (`-colorspace bt709 -color_primaries bt709 -color_trc bt709`), which causes washed-out gamma shifts in QuickTime, Safari, and iOS.
- **NEVER** launch multiple concurrent renders from the same worker loop; process strictly `1` active render job per pipeline while adapting threads to live `IOAccelerator` load.
- **NEVER** splice dialogue segments with raw hard cuts; apply `40ms` `qsin` micro-fades (`afade` / `acrossfade`) to eliminate zero-crossing pops.

## Verification Gate
1. Inspect stream metadata with `ffprobe -v error -show_streams out.mp4` and verify `codec_name=h264`, `pix_fmt=yuv420p`, `color_space=bt709`, and `sample_rate=48000`.
2. Verify final mastered loudness with `ffmpeg -nostats -i out.mp4 -filter_complex ebur128=peak=true -f null -` and confirm Integrated Loudness is `-14.0 +/- 0.4 LUFS` and True Peak is `<= -1.5 dBTP`.
3. Confirm `Normalization Type: Linear` appears in Pass 2 `loudnorm` summary logs (never `Dynamic`).

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
