---
name: "realtime-voice-webrtc-agent"
description: "Architect sub-500ms WebRTC and WebSocket voice AI agents with AudioWorklet PCM ring buffers, debounced VAD barge-in interruption, instant TTS buffer flushing, turn state machines, and transcript sync."
version: "1.0.0"
category: "02-rag-voice-telegram"
tags: ["voice-ai", "webrtc", "audioworklet", "vad-barge-in", "realtime-audio", "pcm-streaming"]
globs: ["**/voice/**/*.ts", "**/audio/**/*.ts", "**/realtime/**/*.ts", "**/*worklet*.js", "**/*worklet*.ts"]
---

# Sub-500ms WebRTC & WebSocket Realtime Voice Agents

## When to Activate
Activate this skill when engineering full-duplex realtime voice agents (OpenAI Realtime WebRTC/WS, Gemini Live API, LiveKit / Pipecat pipelines, custom STT-LLM-TTS voice loops), `AudioWorklet` PCM16 players, Voice Activity Detection (VAD) barge-in handling, or live synchronized audio transcripts.

## Why Default LLM Output Fails
- **Talking over the user on barge-in:** Naive implementations send `response.cancel` to the server when the user interrupts, yet leave `1.5-4.0 seconds` of pre-buffered PCM chunks playing inside the browser `AudioContext`, causing awkward dual-talk.
- **Ghost audio from stale turns:** Late in-flight WebSocket audio packets from Turn `N` arrive `80ms` after a barge-in flush and play at the start of Turn `N+1` because packets lack a monotonic `generationId` fence.
- **Main-thread glitches & sample-rate distortion:** Using deprecated `ScriptProcessorNode` causes UI-jank audio crackles, while feeding `24kHz` Int16 TTS chunks directly into a `48kHz` `AudioContext` without matching sample rate or resampling plays chipmunk-pitched audio at 2x speed.
- **Hair-trigger false interruptions & transcript desync:** Triggering barge-in on a single `20ms` cough or speaker-echo frame cuts off the assistant constantly, and saving the *entire pre-generated* LLM text into conversation memory when the user interrupted at word 4 poisons the next turn's context.

## Production Patterns

### 1. Zero-GC `AudioWorkletProcessor` PCM16 Ring Buffer with `generationId` Instant Flush
Pre-allocate a fixed `Float32Array` ring buffer off the main UI thread, hold playback for a `48ms` adaptive jitter cushion before draining, and drop stale chunks instantly whenever `generationId` increments on barge-in.

```javascript
// public/pcm-playback-worklet.js — Register via audioContext.audioWorklet.addModule()
class PcmRingPlaybackProcessor extends AudioWorkletProcessor {
  constructor(options) {
    super();
    const capacitySamples = options?.processorOptions?.capacitySamples ?? 24000 * 30; // 30s @ 24kHz
    this.ring = new Float32Array(capacitySamples);
    this.capacity = capacitySamples;
    this.readIdx = this.writeIdx = this.buffered = this.activeGenId = this.playedSamplesInGen = 0;
    this.jitterThreshold = Math.floor(sampleRate * 0.048); // 48ms anti-underrun pre-buffer
    this.draining = false;

    this.port.onmessage = (evt) => {
      const msg = evt.data;
      if (msg.type === "FLUSH") {
        this.activeGenId = msg.genId;
        this.readIdx = this.writeIdx = this.buffered = this.playedSamplesInGen = 0;
        this.draining = false;
        return;
      }
      if (msg.type === "PUSH_PCM16" && msg.genId === this.activeGenId) {
        const pcm16 = new Int16Array(msg.buffer);
        for (let i = 0; i < pcm16.length && this.buffered < this.capacity; i++) {
          this.ring[this.writeIdx] = pcm16[i] / 32768.0;
          this.writeIdx = (this.writeIdx + 1) % this.capacity;
          this.buffered++;
        }
        if (!this.draining && this.buffered >= this.jitterThreshold) this.draining = true;
      }
    };
  }

  process(_inputs, outputs) {
    const out = outputs[0][0];
    if (!this.draining || this.buffered === 0) {
      out.fill(0);
      this.draining = false;
      return true;
    }
    let consumed = 0;
    for (let i = 0; i < out.length; i++) {
      if (this.buffered > 0) {
        out[i] = this.ring[this.readIdx];
        this.readIdx = (this.readIdx + 1) % this.capacity;
        this.buffered--;
        consumed++;
      } else {
        out[i] = 0;
        this.draining = false;
      }
    }
    this.playedSamplesInGen += consumed;
    if ((this.playedSamplesInGen & 2047) < 128) {
      this.port.postMessage({ type: "PLAYED_PROGRESS", genId: this.activeGenId, playedMs: Math.round((this.playedSamplesInGen / sampleRate) * 1000) });
    }
    return true;
  }
}

registerProcessor("pcm-ring-playback", PcmRingPlaybackProcessor);
```

### 2. Turn-Taking State Machine with `180ms` Debounced VAD Barge-In & Transcript Truncation
```typescript
export type VoiceTurnState = "IDLE" | "LISTENING" | "THINKING" | "SPEAKING";

export interface RealtimeTransport {
  sendControl(event: { type: "response.cancel" | "conversation.item.truncate"; itemId?: string; audioEndMs?: number }): void;
}

export class VoiceTurnController {
  private state: VoiceTurnState = "IDLE";
  private generationId = 1;
  private consecutiveSpeechMs = 0;
  private activeItemId: string | null = null;
  private playedAudioMs = 0;

  constructor(
    private readonly workletPort: MessagePort,
    private readonly transport: RealtimeTransport,
    private readonly bargeInHoldMs = 180, // Ignore <180ms keyboard clicks / coughs
  ) {
    this.workletPort.onmessage = (evt) => {
      if (evt.data?.type === "PLAYED_PROGRESS" && evt.data.genId === this.generationId) {
        this.playedAudioMs = evt.data.playedMs;
      }
    };
  }

  getState(): VoiceTurnState { return this.state; }
  startListening() { this.state = "LISTENING"; this.consecutiveSpeechMs = 0; }
  onUserTurnCommitted() { if (this.state === "LISTENING") this.state = "THINKING"; }

  onAssistantAudioChunk(itemId: string, pcm16Buffer: ArrayBuffer) {
    if (this.state === "THINKING" || this.state === "SPEAKING") {
      this.state = "SPEAKING";
      this.activeItemId = itemId;
      this.workletPort.postMessage({ type: "PUSH_PCM16", genId: this.generationId, buffer: pcm16Buffer }, [pcm16Buffer]);
    }
  }

  /** Feed every 20ms client VAD frame (speechProb in 0..1). */
  onVadFrame(speechProb: number, frameDurationMs = 20) {
    if (speechProb >= 0.65) {
      this.consecutiveSpeechMs += frameDurationMs;
      if (this.state === "SPEAKING" && this.consecutiveSpeechMs >= this.bargeInHoldMs) this.triggerBargeIn();
    } else {
      this.consecutiveSpeechMs = 0;
    }
  }

  triggerBargeIn() {
    const [interruptedItem, heardMs] = [this.activeItemId, this.playedAudioMs];
    // 1. Increment generation fence and flush local speaker ring buffer in <5ms!
    this.generationId++;
    this.playedAudioMs = 0;
    this.activeItemId = null;
    this.workletPort.postMessage({ type: "FLUSH", genId: this.generationId });

    // 2. Cancel upstream LLM/TTS generation and truncate context to ONLY what the user actually heard.
    this.transport.sendControl({ type: "response.cancel" });
    if (interruptedItem) {
      this.transport.sendControl({ type: "conversation.item.truncate", itemId: interruptedItem, audioEndMs: heardMs });
    }
    this.state = "LISTENING";
    this.consecutiveSpeechMs = 0;
  }
}
```

Always request microphone streams with acoustic echo cancellation enabled (`navigator.mediaDevices.getUserMedia({ audio: { echoCancellation: true, noiseSuppression: true, autoGainControl: true, channelCount: 1 } })`) and prefer **WebRTC data/audio tracks over UDP** for client-to-edge voice hops (`< 350-500ms` mouth-to-ear latency) rather than TCP WebSockets on lossy mobile networks.

## Hard Rules (NEVER)
1. **NEVER** wait for full LLM text completion before starting TTS synthesis/playback — stream sentence clauses or native speech-to-speech PCM frames incrementally.
2. **NEVER** handle barge-in by canceling only the server response while leaving client `AudioWorklet` buffers draining old speech, and never omit a `generationId` fence against late-arriving network packets.
3. **NEVER** use `ScriptProcessorNode` or allocate large typed arrays per audio quantum (`128` frames) inside `AudioWorkletProcessor.process()`.
4. **NEVER** capture microphone input without `echoCancellation: true` or trigger barge-in on single `< 100ms` transient noise spikes.
5. **NEVER** retain unplayed assistant transcript text in LLM conversation history after a mid-sentence user interruption — always truncate to `playedAudioMs`.

## Verification Gate
- Buffer `5 seconds` of PCM16 speech into the player, fire `triggerBargeIn()` at `1,200ms`, and assert local audio output zeroes within `< 30ms`, `conversation.item.truncate` reports `audioEndMs` near `1200`, and late packets tagged with old `genId` produce `0` audible samples.
- Verify `AudioContext({ sampleRate: 24000 })` (or explicit polyphase resampler) matches the upstream TTS/model PCM sample rate (`16kHz` vs `24kHz`) with zero pitch shift.
- Feed a `40ms` impulse click (`2` frames of `speechProb = 0.9` followed by silence) while `SPEAKING` and confirm playback is NOT falsely interrupted.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
