---
name: "ai-streaming-chat-ui"
description: "Ship resilient SSE and Vercel AI SDK streaming chat UIs with smart scroll-lock release on user scroll-up, AbortController cancellation cleanup, typed tool-call states, and jittered Retry-After backoff."
version: "1.0.0"
category: "02-rag-voice-telegram"
tags: ["streaming-ui", "sse", "vercel-ai-sdk", "react-chat", "abort-controller", "tool-ui"]
globs: ["**/chat/**/*.tsx", "**/chat/**/*.ts", "**/components/**/*stream*.tsx", "**/hooks/**/*chat*.ts"]
---

# Resilient AI Streaming Chat UI & Tool-Call State

## When to Activate
Activate this skill when building or fixing streaming LLM chat interfaces, Server-Sent Events (SSE) / NDJSON token readers, Vercel AI SDK `useChat` custom workflows, progressive tool-invocation cards, or cancelable streaming UX in React and TypeScript.

## Why Default LLM Output Fails
- **Hostile scroll-jacking:** Naive `useEffect(() => bottomRef.scrollIntoView(), [messages])` violently yanks the viewport to the bottom on every 20ms token delta while the user is trying to scroll up and read earlier code.
- **Zombie SSE streams & memory leaks:** Switching conversations, unmounting components, or clicking "Stop" without aborting an active `AbortController` leaves background `ReadableStream` loops mutating stale state and burning tokens.
- **Unstable React message keys:** Generating inline `id: Math.random()` or array-index keys causes React to remount code blocks and copy buttons on every streamed chunk, destroying text selection.
- **Broken tool-call transitions & blind retries:** Rendering raw partial tool JSON crashes `JSON.parse()`, while retrying a mid-stream disconnect from byte `0` without server idempotency duplicates messages or triggers `429` retry storms.

## Production Patterns

### 1. Lifecycle-Safe SSE Stream Hook with `AbortController` & `Retry-After` Backoff
```typescript
import { useCallback, useEffect, useRef, useState } from "react";

export type ToolInvocationState =
  | { callId: string; toolName: string; phase: "streaming-args"; partialJson: string }
  | { callId: string; toolName: string; phase: "executing"; args: unknown }
  | { callId: string; toolName: string; phase: "done"; args: unknown; result: unknown }
  | { callId: string; toolName: string; phase: "error"; errorText: string };

export interface ChatTurnMessage {
  id: string; role: "user" | "assistant"; text: string;
  status: "streaming" | "complete" | "stopped" | "error";
  tools: Record<string, ToolInvocationState>;
}

async function fetchWithRateLimitBackoff(url: string, init: RequestInit, maxRetries = 3): Promise<Response> {
  for (let attempt = 0; attempt <= maxRetries; attempt++) {
    const res = await fetch(url, init);
    if ((res.status !== 429 && res.status !== 503) || attempt === maxRetries) return res;
    const retryHeader = Number(res.headers.get("Retry-After"));
    const baseMs = Number.isFinite(retryHeader) && retryHeader > 0 ? retryHeader * 1000 : Math.min(8_000, 500 * 2 ** attempt);
    await new Promise((resolve, reject) => {
      const timer = setTimeout(resolve, baseMs + Math.floor(Math.random() * 250));
      init.signal?.addEventListener("abort", () => {
        clearTimeout(timer);
        reject(new DOMException("Aborted during backoff", "AbortError"));
      }, { once: true });
    });
  }
  throw new Error("Exhausted rate-limit retries");
}

export function useResilientChatStream(endpoint: string) {
  const [messages, setMessages] = useState<ChatTurnMessage[]>([]);
  const [isStreaming, setIsStreaming] = useState(false);
  const abortRef = useRef<AbortController | null>(null);
  const stopStream = useCallback(() => { abortRef.current?.abort(); abortRef.current = null; }, []);

  useEffect(() => () => abortRef.current?.abort(), []); // Clean unmount abort

  const sendMessage = useCallback(async (prompt: string) => {
    abortRef.current?.abort();
    const controller = new AbortController();
    abortRef.current = controller;
    const [userMsgId, assistantMsgId] = [crypto.randomUUID(), crypto.randomUUID()];

    setMessages((prev) => [
      ...prev,
      { id: userMsgId, role: "user", text: prompt, status: "complete", tools: {} },
      { id: assistantMsgId, role: "assistant", text: "", status: "streaming", tools: {} },
    ]);
    setIsStreaming(true);
    const patchAssistant = (fn: (m: ChatTurnMessage) => ChatTurnMessage) =>
      setMessages((prev) => prev.map((m) => (m.id === assistantMsgId ? fn(m) : m)));

    try {
      const res = await fetchWithRateLimitBackoff(endpoint, {
        method: "POST",
        headers: { "Content-Type": "application/json", "Idempotency-Key": userMsgId },
        body: JSON.stringify({ messageId: userMsgId, prompt }),
        signal: controller.signal,
      });
      if (!res.ok || !res.body) throw new Error(`HTTP ${res.status}`);

      const reader = res.body.pipeThrough(new TextDecoderStream()).getReader();
      let lineBuf = "";
      while (true) {
        const { value, done } = await reader.read();
        if (done) break;
        const lines = (lineBuf + value).split("\n");
        lineBuf = lines.pop() ?? "";

        for (const raw of lines) {
          if (!raw.startsWith("data: ")) continue;
          const payload = raw.slice(6).trim();
          if (!payload || payload === "[DONE]") continue;
          const evt = JSON.parse(payload);
          patchAssistant((m) => {
            if (evt.type === "text-delta") return { ...m, text: m.text + evt.delta };
            if (evt.type === "tool-executing") return { ...m, tools: { ...m.tools, [evt.callId]: { callId: evt.callId, toolName: evt.toolName, phase: "executing", args: evt.args } } };
            if (evt.type === "tool-result") return { ...m, tools: { ...m.tools, [evt.callId]: { callId: evt.callId, toolName: evt.toolName, phase: "done", args: evt.args, result: evt.result } } };
            if (evt.type === "tool-error") return { ...m, tools: { ...m.tools, [evt.callId]: { callId: evt.callId, toolName: evt.toolName, phase: "error", errorText: evt.error } } };
            return m;
          });
        }
      }
      patchAssistant((m) => ({ ...m, status: "complete" }));
    } catch (err) {
      const isAbort = err instanceof DOMException && err.name === "AbortError";
      patchAssistant((m) => ({ ...m, status: isAbort ? "stopped" : "error" }));
    } finally {
      if (abortRef.current === controller) { abortRef.current = null; setIsStreaming(false); }
    }
  }, [endpoint]);

  return { messages, isStreaming, sendMessage, stopStream };
}
```

### 2. rAF-Coalesced Smart Scroll Lock (Releases Immediately When User Scrolls Up)
```tsx
import { useCallback, useEffect, useRef, useState } from "react";

export function useSmartStreamScroll(streamContentDependency: unknown) {
  const containerRef = useRef<HTMLDivElement | null>(null);
  const isPinnedRef = useRef(true);
  const rafRef = useRef<number | null>(null);
  const [showJumpPill, setShowJumpPill] = useState(false);

  const handleScroll = useCallback(() => {
    const el = containerRef.current;
    if (!el) return;
    const pinned = el.scrollHeight - el.scrollTop - el.clientHeight <= 48;
    isPinnedRef.current = pinned;
    setShowJumpPill(!pinned);
  }, []);

  const jumpToBottom = useCallback(() => {
    if (!containerRef.current) return;
    isPinnedRef.current = true;
    setShowJumpPill(false);
    containerRef.current.scrollTo({ top: containerRef.current.scrollHeight, behavior: "smooth" });
  }, []);

  useEffect(() => {
    if (!isPinnedRef.current || rafRef.current !== null) return;
    rafRef.current = requestAnimationFrame(() => {
      rafRef.current = null;
      if (containerRef.current && isPinnedRef.current) containerRef.current.scrollTop = containerRef.current.scrollHeight;
    });
  }, [streamContentDependency]);

  useEffect(() => () => { if (rafRef.current !== null) cancelAnimationFrame(rafRef.current); }, []);

  return { containerRef, handleScroll, showJumpPill, jumpToBottom };
}
```

## Hard Rules (NEVER)
1. **NEVER** force `scrollIntoView()` on every streamed token without checking `distanceFromBottom <= 48` — immediately detach auto-scroll when the user scrolls upward.
2. **NEVER** wipe already-streamed assistant tokens when `AbortController.abort()` fires; transition the message status cleanly to `"stopped"`.
3. **NEVER** use array indices or regenerated random keys for message items or streamed markdown blocks; mint stable `crypto.randomUUID()` IDs once before the `fetch` starts.
4. **NEVER** call `JSON.parse()` on partial tool-call argument chunks without guarding incomplete frames or keeping a distinct `"streaming-args"` state.
5. **NEVER** hammer `429`/`503` endpoints in tight loops without honoring `Retry-After` headers plus random jitter (`0-250ms`) and abort-signal cancellation during sleep.

## Verification Gate
- Start a 500-token stream, scroll upward `120px` mid-generation, and verify `scrollTop` remains stationary while the "Jump to latest" indicator appears.
- Click "Stop" mid-stream (and test route navigation unmount) in Chrome DevTools Network tab: confirm the active HTTP stream terminates immediately and partial assistant text remains visible.
- Simulate a `429` response with `Retry-After: 1` and a `tool-error` SSE frame, confirming clean exponential recovery and non-crashing tool error cards.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
