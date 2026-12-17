---
name: "root-cause-systematic-debugger"
description: "Execute a strict 4-phase scientific debugging protocol: deterministic reproduction, data-flow and git-bisect fault isolation, single-hypothesis verification, and test-first root-cause fixes without shotgun patching."
version: "1.0.0"
category: "07-testing-qa-debugging"
tags: ["debugging", "root-cause-analysis", "git-bisect", "regression-testing", "incident-response", "reliability"]
globs: ["**/*.ts", "**/*.tsx", "**/*.js", "**/*.py", "**/*.go", "**/*.rs"]
---

# 4-Phase Systematic Root-Cause Debugger

## When to Activate
- Investigating production incidents, failing CI builds, race conditions, silent data corruption, unexpected `undefined`/`None` crashes, or regression bugs.
- Anytime a quick intuition fails on the first try or multiple layers (frontend -> API -> queue -> database) interact.
- Enforcing disciplined engineering troubleshooting when tempted to "just try adding a null check, retry, or timeout."

## Why Default LLM Output Fails
- **Symptom-masking shotgun patches:** Default LLM debugging slaps `user?.profile?.id ?? ''`, `try { ... } catch {}`, or longer timeouts directly on the crash line—converting an immediate loud exception into silent downstream data corruption.
- **Editing before reproducing:** Modifying production files without a deterministic failing test makes it impossible to prove whether the change cured the root defect or merely shifted timing.
- **Multi-variable guessing:** Changing three files simultaneously (config + query + state hook) obscures which edit mattered and leaves dead defensive cruft across the codebase.
- **Infinite spiral after failed guesses:** Stacking a third, fourth, and fifth speculative patch onto unverified previous guesses instead of reverting cleanly and questioning the architectural mental model.

## Production Patterns

### Phase 1: Deterministic Reproduction Before Touching Source
Read the complete stack trace, error code, and input state verbatim. Before editing **any** production file, create a minimal reproduction command or automated test that triggers the exact failure deterministically (pinning clock, random seed, concurrency order, or payload).

### Phase 2: Binary-Search Fault Isolation & Automated `git bisect`
Trace data backward from the crash site across every function boundary until you locate the **first point where a domain invariant turned false** (where valid data became invalid). For regressions with an unknown introducing commit, automate `git bisect run` rather than reading diffs manually:

```bash
#!/usr/bin/env bash
# scripts/bisect-verify.sh — exit 0 = good, exit 1 = bad, exit 125 = skip unbuildable commit
set -uo pipefail

pnpm install --frozen-lockfile --prefer-offline >/dev/null 2>&1 || exit 125
pnpm --filter @acme/billing build >/dev/null 2>&1 || exit 125

# Run the exact isolated reproduction test
pnpm --filter @acme/billing vitest run src/proration.repro.test.ts
status=$?

if [ "$status" -eq 0 ]; then
  exit 0
else
  exit 1
fi
```

```bash
# Pinpoint the exact regressing commit across 500 commits in ~9 steps:
chmod +x scripts/bisect-verify.sh
git bisect start HEAD v2.14.0
git bisect run ./scripts/bisect-verify.sh
git bisect reset
```

### Phase 3: Single Falsifiable Hypothesis & Boundary Instrumentation
Formulate **one** explicit written hypothesis at a time:
- *Weak:* "Something in caching or async middleware is mutating headers."
- *Falsifiable:* "`AuthClient.request()` mutates a module-shared `DEFAULT_HEADERS` object in place when attaching `Authorization`, leaking user A's bearer token into concurrent user B requests."

Verify with minimal boundary instrumentation (or a targeted assertion) that logs exact inputs, object identity/hashes, and invariant violations at module seams—and **immediately `git checkout --` any diagnostic edit or failed hypothesis** before testing another.

### Phase 4: Failing Regression Test First + Invariant-Level Fix
Encode the root cause as a permanent automated regression test, confirm it fails for the exact expected reason (**Red**), apply the smallest invariant-restoring fix at the origin boundary, confirm it passes (**Green**), and strip all temporary diagnostic logging.

```ts
// Example: Root-cause regression test + origin boundary fix (no downstream null-check band-aid)
// 1. Regression test proving concurrent calls cannot cross-contaminate headers:
import { describe, it, expect } from 'vitest';
import { createApiClient } from './api-client';

describe('createApiClient concurrent header isolation', () => {
  it('never leaks per-request Authorization headers across parallel calls', async () => {
    const seenAuthHeaders: string[] = [];
    const client = createApiClient({
      transport: async (_url, init) => {
        await new Promise((r) => setTimeout(r, 10));
        seenAuthHeaders.push(new Headers(init?.headers).get('authorization') ?? 'missing');
        return new Response(JSON.stringify({ ok: true }), { status: 200 });
      },
    });

    await Promise.all([
      client.get('/me', { token: 'token-tenant-alpha' }),
      client.get('/me', { token: 'token-tenant-bravo' }),
    ]);

    expect(seenAuthHeaders).toEqual(['Bearer token-tenant-alpha', 'Bearer token-tenant-bravo']);
  });
});

// 2. Origin fix inside createApiClient: freeze shared defaults and clone per call
const BASE_HEADERS = Object.freeze({ 'accept': 'application/json' });

export function buildRequestHeaders(token?: string): Headers {
  const headers = new Headers(BASE_HEADERS);
  if (token) headers.set('authorization', `Bearer ${token}`);
  return headers;
}
```

### The Two-Strike Stop Rule
If **2 consecutive root-cause hypotheses are falsified** (or 2 fix attempts fail tests):
1. **STOP writing patches immediately.** Revert the working tree back to a clean baseline.
2. Re-read the full end-to-end execution path without skimming.
3. Present the 2 disproven hypotheses, observed evidence, and remaining fault boundaries to the user/architect before attempting a third change.

## Hard Rules (NEVER)
- **NEVER modify production code before establishing a reproduction** (or documenting why reproduction requires targeted read-only telemetry first in live environments).
- **NEVER silence an exception with empty `catch {}`, blind `?.` fallbacks, or arbitrary sleep delays** when the upstream caller violated a non-null contract. Fix the producer or validate strictly at the ingress boundary.
- **NEVER stack a new speculative fix on top of a previous failed fix.** Revert failed edits completely before testing the next hypothesis.
- **NEVER bundle unrelated formatting, renaming, or refactoring into a bug-fix diff.** Keep root-cause diffs surgical and bisectable.
- **NEVER push a bug fix without a regression test that fails when the fix is reverted** and removing every temporary `console.log` / `print` probe.

## Verification Gate
1. State the root cause in one sentence naming the exact invariant violation, file/function origin, and trigger condition.
2. Temporarily stash/revert the production fix and confirm the new regression test **fails** with the original defect signature.
3. Re-apply the fix and run the full test suite + typecheck + linter to confirm zero collateral regressions.
4. Run `git diff` to verify zero leftover debug logs, commented-out experiments, or unrelated file edits remain.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
