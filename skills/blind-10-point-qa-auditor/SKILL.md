---
name: "blind-10-point-qa-auditor"
description: "Eliminate LLM self-grading bias with clean-context Author-vs-Auditor separation and a binary 10-gate Quality Gate rubric covering spec compliance, API accuracy, security, edge cases, and regressions."
version: "1.0.0"
category: "01-ai-agents-mcp"
tags: ["blind-qa", "quality-gate", "code-review", "subagent-audit", "verification", "anti-hallucination"]
globs: ["**/qa/**/*.ts", "**/audit/**/*.ts", ".agents/skills/**/*qa*/**", ".claude/agents/**"]
---

# Blind 10-Point Quality Gate & Author-Auditor Separation

## When to Activate
Activate this skill when verifying medium-to-large coding agent deliverables, automating pre-merge subagent code audits, building Author-vs-Auditor quality pipelines, or establishing an independent `10/10` Quality Gate before presenting completed work to a user.

## Why Default LLM Output Fails
- **Autoregressive self-grading bias:** When the authoring agent is asked "review your code and score it out of 10," it shares the exact hallucinated API assumptions, skipped edge cases, and sunk-cost narrative that produced the defect, routinely scoring broken builds `9.5/10`.
- **Narrative contamination:** Passing the author's conversational summary ("I carefully handled all edge cases and verified types") into the reviewer primes the reviewer to trust claims rather than inspecting actual files and command exit codes.
- **Fuzzy fractional scoring:** Vague 1-10 holistic scores let critical flaws hide behind polite averages ("8/10, minor SQL injection risk"). Only binary `0 | 1` scoring across 10 orthogonal gates with hard-blocker vetoes prevents silent compromises.
- **Infinite rework ping-pong:** Unbounded author-auditor loops burn tokens endlessly on stylistic nitpicks unless defects cite exact `file:line` evidence and terminate at a strict iteration cap.

## Production Patterns

### 1. Binary 10-Gate Quality Gate Schema & Hard-Blocker Invariants
Every gate scores strictly `0` (fail) or `1` (pass) with mandatory artifact evidence. Any `0` on a hard-blocker gate (`spec_completeness`, `build_and_types`, `factual_api_accuracy`, `security_and_secrets`, or `regression_tests`) forces `verdict: "REJECT_REWORK"` regardless of total score.

```typescript
import { z } from "zod";

export const HARD_BLOCKER_GATES = [
  "spec_completeness",
  "build_and_types",
  "factual_api_accuracy",
  "security_and_secrets",
  "regression_tests",
] as const;

export const ALL_TEN_GATES = [
  ...HARD_BLOCKER_GATES,
  "edge_cases_and_bounds",
  "error_recovery_semantics",
  "performance_and_resources",
  "codebase_conventions",
  "ux_a11y_or_api_ergonomics",
] as const;

export type GateId = (typeof ALL_TEN_GATES)[number];

export const GateResultSchema = z.object({
  gate: z.enum(ALL_TEN_GATES),
  passed: z.boolean().describe("Strict binary pass (true=1, false=0); no partial credit"),
  evidence: z.string().min(8).max(400).describe("Exact file:line or command exit output inspected"),
  defect: z.string().max(400).nullable().describe("Actionable fix required if passed is false"),
});

export const BlindQaReportSchema = z.object({
  gates: z.array(GateResultSchema).length(10),
  scoreOutOf10: z.number().int().min(0).max(10),
  blockingFailures: z.array(z.enum(ALL_TEN_GATES)),
  verdict: z.enum(["ACCEPT", "REJECT_REWORK"]),
  reworkInstructions: z.array(z.string().min(10).max(500)).max(10),
});

export type BlindQaReport = z.infer<typeof BlindQaReportSchema>;
```

### 2. Clean-Context Blind QA Runner (Zero Author Narrative Leakage)
Harvest real filesystem diffs and deterministic command outputs directly from the workspace, strip all author chain-of-thought, invoke an isolated auditor context, and enforce deterministic verdict math after schema parsing.

```typescript
import { execFileSync } from "node:child_process";

export interface IsolatedAuditorModel {
  auditCleanContext(systemPrompt: string, payloadJson: string): Promise<BlindQaReport>;
}

function captureCommand(cmd: string, args: string[]): { exitCode: number; output: string } {
  try {
    const out = execFileSync(cmd, args, { encoding: "utf8", timeout: 45_000, stdio: ["ignore", "pipe", "pipe"] });
    return { exitCode: 0, output: out.slice(0, 12_000) };
  } catch (err: unknown) {
    const e = err as { status?: number; stdout?: string; stderr?: string };
    return {
      exitCode: e.status ?? 1,
      output: `${e.stdout ?? ""}\n${e.stderr ?? ""}`.slice(0, 12_000),
    };
  }
}

export async function runBlindQualityGate(
  auditor: IsolatedAuditorModel,
  originalUserSpec: string,
  baseRef = "HEAD",
): Promise<BlindQaReport> {
  // Collect ONLY ground-truth artifacts — never pass the authoring agent's chat transcript.
  const gitDiff = captureCommand("git", ["diff", baseRef, "--unified=3"]);
  const gitStatus = captureCommand("git", ["status", "--short"]);
  const typecheck = captureCommand("npm", ["run", "--if-present", "typecheck"]);
  const testSuite = captureCommand("npm", ["test", "--if-present"]);

  const cleanAuditBundle = JSON.stringify({
    originalUserSpec,
    groundTruthCommands: { gitStatus, typecheck, testSuite },
    actualGitDiff: gitDiff.output,
  });

  const systemPrompt = [
    "You are an independent Blind QA Auditor running in a clean context.",
    "You did NOT write this code. Grade strictly against originalUserSpec and groundTruthCommands.",
    "Evaluate all 10 gates independently. Mark passed=false if evidence is missing, a command exited non-zero,",
    "an imported symbol/API flag is unverified, unfinished stub markers remain, or secrets/authz are exposed.",
  ].join(" ");

  const rawReport = await auditor.auditCleanContext(systemPrompt, cleanAuditBundle);

  // Deterministic post-enforcement: never trust the LLM's arithmetic or leniency on hard blockers.
  const seen = new Set(rawReport.gates.map((g) => g.gate));
  if (seen.size !== 10) {
    throw new Error(`Blind QA report must evaluate all 10 unique gates (got ${seen.size}).`);
  }

  const failedGates = rawReport.gates.filter((g) => !g.passed).map((g) => g.gate);
  const hardBlocks = failedGates.filter((g) => (HARD_BLOCKER_GATES as readonly string[]).includes(g));
  const computedScore = 10 - failedGates.length;
  const deterministicVerdict =
    hardBlocks.length === 0 && computedScore >= 9 ? "ACCEPT" : "REJECT_REWORK";

  return {
    ...rawReport,
    scoreOutOf10: computedScore,
    blockingFailures: failedGates,
    verdict: deterministicVerdict,
  };
}
```

Cap automated author-rework loops at `MAX_QA_ITERATIONS = 3`. If iteration 3 still returns `REJECT_REWORK`, halt execution and surface the exact failing gates and `file:line` evidence to the human operator rather than looping indefinitely.

## Hard Rules (NEVER)
1. **NEVER** run the 10-point Quality Gate inside the same agent conversation context that authored the code — always spawn a clean-context subagent or isolated model call.
2. **NEVER** include the authoring agent's self-assessment, excuses, or conversational claims in the auditor's input payload; pass only the original spec, real disk diffs/files, and actual CLI exit outputs.
3. **NEVER** award `verdict: "ACCEPT"` if any hard-blocker gate (`spec_completeness`, `build_and_types`, `factual_api_accuracy`, `security_and_secrets`, `regression_tests`) failed, even at `9/10`.
4. **NEVER** trust LLM-summed totals without recomputing `scoreOutOf10` and `verdict` deterministically in host code.
5. **NEVER** allow an automated rework loop to exceed `3` audit cycles without escalating blocking evidence to the user.

## Verification Gate
- Seed a synthetic diff containing a broken TypeScript type or missing spec requirement and verify `runBlindQualityGate` emits `verdict: "REJECT_REWORK"` with the exact `file:line` defect.
- Inspect the auditor prompt payload and confirm `0` bytes of author chat history or chain-of-thought leak into `cleanAuditBundle`.
- Verify all 10 unique gate IDs are present in `gates` and `scoreOutOf10` equals the exact count of `passed === true` gates.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
