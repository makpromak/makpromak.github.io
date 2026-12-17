---
name: "llm-evals-regression-gate"
description: "Gate CI/CD pull requests with a two-tier LLM evaluation harness combining deterministic schema/tool/citation assertions, position-debiased binary LLM-as-Judge rubrics, golden datasets, and cost budgets."
version: "1.0.0"
category: "02-rag-voice-telegram"
tags: ["llm-evals", "ci-cd", "llm-as-judge", "regression-testing", "ai-quality", "benchmarking"]
globs: ["**/evals/**/*.ts", "**/evals/**/*.py", "**/evals/**/*.jsonl", ".github/workflows/*eval*.yml"]
---

# CI-Gated LLM Evaluation & Regression Harness

## When to Activate
Activate this skill when building automated LLM evaluation suites, prompt/RAG regression gates in GitHub Actions, calibrated `LLM-as-Judge` graders, golden failure datasets, or latency and token-cost guardrails for AI features.

## Why Default LLM Output Fails
- **Expensive Judge-first pipelines:** Running a frontier `LLM-as-Judge` on outputs that already failed JSON parsing, called the wrong tool, leaked a forbidden regex, or blew the latency budget wastes money and masks deterministic bugs.
- **Unreliable 1-to-5 Likert scales:** Asking a judge model *"Rate helpfulness from 1 to 5"* yields noisy `4.0` clusters with poor inter-run agreement, verbosity bias (longer answers win even when wrong), and position bias (Candidate A beats Candidate B ~60%+ of the time when shown first).
- **Synthetic happy-path toys:** Auto-generated trivia benchmarks pass at `99%` while real user edge cases (ambiguous dates, prompt injections, empty retrieval sets) regress silently on prompt edits.
- **Zero CI enforcement:** Scripts that print pretty tables without asserting thresholds or returning a non-zero process exit code (`process.exit(1)`) never prevent broken prompts from merging.

## Production Patterns

### 1. Two-Tier CI Evaluation Runner (Deterministic Gate First + Cost/Latency Budgets)
Run `$0` deterministic structural assertions **before** invoking any judge model, cap p95 latency and per-case USD spend, and fail CI (`exit 1`) on any golden-blocker regression or aggregate pass-rate drop.

```typescript
import fs from "node:fs";

export interface GoldenEvalCase {
  id: string;
  isHardBlocker: boolean;
  inputPrompt: string;
  contextChunks: Array<{ id: string; text: string }>;
  expectedTool?: string;
  forbiddenRegex?: string;
  maxLatencyMs: number;
  maxCostUsd: number;
  referenceFacts: string[];
}

export interface SystemUnderTestResult {
  outputText: string;
  calledTools: string[];
  latencyMs: number;
  costUsd: number;
}

export async function runCiEvalSuite(
  jsonlPath: string,
  runSut: (c: GoldenEvalCase) => Promise<SystemUnderTestResult>,
  runBinaryJudge: (c: GoldenEvalCase, answer: string) => Promise<{ faithful: boolean; complete: boolean; note: string }>,
  minPassRate = 0.92,
) {
  const cases: GoldenEvalCase[] = fs
    .readFileSync(jsonlPath, "utf8")
    .split("\n")
    .filter((line) => line.trim().length > 0)
    .map((line) => JSON.parse(line));

  const failures: Array<{ id: string; blocker: boolean; reason: string }> = [];
  const latencies: number[] = [];

  for (const tc of cases) {
    const res = await runSut(tc);
    latencies.push(res.latencyMs);

    // Tier 1: Deterministic $0 assertions short-circuit before paying for LLM-as-Judge!
    const tier1Errors: string[] = [];
    if (!res.outputText.trim()) tier1Errors.push("Empty outputText");
    if (tc.expectedTool && !res.calledTools.includes(tc.expectedTool)) {
      tier1Errors.push(`Expected tool "${tc.expectedTool}", got [${res.calledTools.join(",")}]`);
    }
    if (tc.forbiddenRegex && new RegExp(tc.forbiddenRegex, "i").test(res.outputText)) {
      tier1Errors.push(`Matched forbidden pattern /${tc.forbiddenRegex}/`);
    }
    if (res.latencyMs > tc.maxLatencyMs) {
      tier1Errors.push(`Latency ${res.latencyMs}ms > budget ${tc.maxLatencyMs}ms`);
    }
    if (res.costUsd > tc.maxCostUsd) {
      tier1Errors.push(`Cost $${res.costUsd.toFixed(5)} > budget $${tc.maxCostUsd.toFixed(5)}`);
    }

    if (tier1Errors.length > 0) {
      failures.push({ id: tc.id, blocker: tc.isHardBlocker, reason: `TIER1: ${tier1Errors.join("; ")}` });
      continue;
    }

    // Tier 2: Calibrated binary rubric Judge (only reached if Tier 1 passed cleanly).
    const verdict = await runBinaryJudge(tc, res.outputText);
    if (!verdict.faithful || !verdict.complete) {
      failures.push({
        id: tc.id,
        blocker: tc.isHardBlocker,
        reason: `TIER2_JUDGE(faithful=${verdict.faithful}, complete=${verdict.complete}): ${verdict.note}`,
      });
    }
  }

  latencies.sort((a, b) => a - b);
  const p95Ms = latencies[Math.min(latencies.length - 1, Math.floor(latencies.length * 0.95))] ?? 0;
  const passRate = (cases.length - failures.length) / Math.max(1, cases.length);
  const blockerFailures = failures.filter((f) => f.blocker);

  console.error(JSON.stringify({ total: cases.length, passRate, p95Ms, blockerFailures: blockerFailures.length, failures }, null, 2));

  if (blockerFailures.length > 0 || passRate < minPassRate) {
    process.exit(1);
  }
}
```

### 2. Position-Debiased Pairwise & Binary-Rubric LLM-as-Judge
Eliminate first-position and verbosity bias in A/B prompt comparisons by evaluating **both** `(Candidate A, Candidate B)` and swapped `(Candidate B, Candidate A)` at `temperature: 0`. Award a win only when both orderings agree on the same underlying candidate; treat order-dependent flips as a `TIE`.

```typescript
import { z } from "zod";

export const PairwiseVoteSchema = z.object({
  evidenceComparison: z.string().min(15).max(600).describe("Fact-by-fact accuracy comparison ignoring length/fluff"),
  winnerSlot: z.enum(["FIRST", "SECOND", "TIE"]),
});

export type JudgeCaller = (prompt: string) => Promise<z.infer<typeof PairwiseVoteSchema>>;

export async function runPositionDebiasedPairwise(
  judge: JudgeCaller,
  question: string,
  referenceFacts: string[],
  baselineAnswer: string,
  challengerAnswer: string,
): Promise<"CHALLENGER" | "BASELINE" | "TIE"> {
  const buildPrompt = (first: string, second: string) =>
    [
      "Compare FIRST and SECOND strictly on factual faithfulness to REFERENCE_FACTS and conciseness.",
      "Do NOT reward longer answers, markdown formatting flair, or confident tone.",
      `QUESTION: ${question}`,
      `REFERENCE_FACTS: ${JSON.stringify(referenceFacts)}`,
      `<FIRST>\n${first}\n</FIRST>`,
      `<SECOND>\n${second}\n</SECOND>`,
    ].join("\n\n");

  const [forward, swapped] = await Promise.all([
    judge(buildPrompt(baselineAnswer, challengerAnswer)),
    judge(buildPrompt(challengerAnswer, baselineAnswer)),
  ]);

  if (forward.winnerSlot === "SECOND" && swapped.winnerSlot === "FIRST") return "CHALLENGER";
  if (forward.winnerSlot === "FIRST" && swapped.winnerSlot === "SECOND") return "BASELINE";
  return "TIE"; // Inconsistent under slot swap => position bias detected, force neutral TIE.
}
```

## Hard Rules (NEVER)
1. **NEVER** use vague `1..5` or `1..10` subjective judge ratings without binary pass/fail sub-criteria (`faithful: boolean`, `complete: boolean`) backed by extracted evidence quotes prior to the verdict field.
2. **NEVER** trust single-direction A/B pairwise judge comparisons without swapping `(A, B) -> (B, A)` to neutralize positional bias.
3. **NEVER** pay for an `LLM-as-Judge` call on a test case that already failed deterministic schema, tool-name, citation-grounding, latency, or token-cost assertions.
4. **NEVER** evaluate prompts at `temperature > 0` inside the Judge model, or use the exact same fine-tuned checkpoint to grade its own outputs without human-labeled calibration (`>= 30` gold human labels checking Cohen's Kappa / `>= 85%` agreement).
5. **NEVER** leave real production incidents out of `evals/golden-failures.jsonl` — every fixed production hallucination or injection bug must become a permanent `isHardBlocker: true` regression row.

## Verification Gate
- Run the eval runner against an intentionally degraded prompt (wrong tool call + fabricated fact) and assert the process exits with code `1` (`echo $?` === `1`).
- Feed identical answers `(X, X)` and swapped distinct answers `(A, B)` into `runPositionDebiasedPairwise` and verify `(X, X)` yields `"TIE"` with zero directional bias.
- Confirm Tier-1 failures incur `0` Tier-2 Judge API calls in telemetry logs.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
