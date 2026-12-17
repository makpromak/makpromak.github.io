---
name: "multi-agent-debate-orchestrator"
description: "Orchestrate 5-role parallel AI agent debates (Scout, Advocate, Skeptic, Security Veto, Synthesizer) with asymmetric model routing for 60%+ token savings, strict JSON ballots, and hard risk vetoes."
version: "1.0.0"
category: "01-ai-agents-mcp"
tags: ["multi-agent", "orchestration", "agent-debate", "model-routing", "subagents", "architecture-review"]
globs: ["**/agents/**/*.ts", "**/orchestrator/**/*.ts", "**/workflows/**/*.ts", "**/agents/**/*.py"]
---

# 5-Role Multi-Agent Debate & Model-Routed Orchestration

## When to Activate
Activate this skill when building multi-agent review pipelines, architectural decision engines, automated PR/RFC design debates, high-stakes migration planners, or parallel subagent orchestrators where single-agent bias is unacceptable and frontier-model token spend must stay bounded.

## Why Default LLM Output Fails
- **Single-context sycophancy:** Prompting one LLM session to "propose a design, critique it, and finalize" triggers autoregressive confirmation bias — the critic rationalizes the proposal's blind spots instead of uncovering fatal flaws.
- **Sequential echo chambers:** Passing Agent A's draft directly into Agent B and Agent C before independent evaluation anchors every downstream agent on the first framing error.
- **5x frontier token burn:** Spawning five frontier reasoning models that each re-read 120k tokens of raw repository files multiplies cost and latency by 5x without improving accuracy.
- **Unstructured prose consensus:** Merging free-form markdown essays drops minority security warnings; majority voting lets three optimistic builders outvote one catastrophic SQL lock or authz bypass finding.

## Production Patterns

### 1. Strict JSON Ballot Contract & Asymmetric Model Routing Table
Route 1 fast low-cost **Scout** model to distil raw repo files into a compact factual `EvidencePack` (`<= 3,000` tokens), fan out **Advocate**, **Skeptic**, and **SecurityVeto** in parallel on mid-tier models with **zero visibility into each other's drafts**, and reserve the **Frontier** model strictly for final **Synthesizer** arbitration (saving `60-72%` total tokens vs homogeneous frontier swarms).

```typescript
import { z } from "zod";

export const MODEL_ROUTING = {
  scout: "fast-tier",         // e.g., claude-haiku-4-5 / gemini-2.5-flash (high throughput, cheap)
  advocate: "mid-coding",     // e.g., claude-sonnet-4-5 (concrete implementation proposal)
  skeptic: "mid-reasoning",   // e.g., claude-sonnet-4-5 / o4-mini (failure modes, race conditions)
  securityVeto: "mid-sec",    // e.g., claude-sonnet-4-5 (authz, data loss, lock/injection audit)
  synthesizer: "frontier",    // e.g., claude-opus-4-6 / gemini-2.5-pro (final conflict resolution)
} as const;

export const FindingSchema = z.object({
  id: z.string().min(2).max(32),
  severity: z.enum(["INFO", "MEDIUM", "HIGH", "CRITICAL"]),
  evidenceRef: z.string().min(3).max(200).describe("Exact file:line or metric from EvidencePack"),
  claim: z.string().min(10).max(500),
  remediation: z.string().min(10).max(500),
});

export const AgentBallotSchema = z.object({
  role: z.enum(["advocate", "skeptic", "securityVeto"]),
  stance: z.enum(["APPROVE", "APPROVE_WITH_CHANGES", "VETO"]),
  confidence: z.number().min(0).max(1),
  proposedPlanSummary: z.string().max(1200),
  findings: z.array(FindingSchema).max(12),
});

export const SynthesisDecisionSchema = z.object({
  finalVerdict: z.enum(["PROCEED", "REVISE_BEFORE_MERGE", "HARD_BLOCKED"]),
  activeVetoes: z.array(z.string()),
  disagreementsResolved: z.array(
    z.object({ topic: z.string(), winningSide: z.enum(["advocate", "skeptic", "securityVeto"]), rationale: z.string() }),
  ),
  executionSteps: z.array(z.string().min(5)).min(1).max(15),
});

export type AgentBallot = z.infer<typeof AgentBallotSchema>;
export type SynthesisDecision = z.infer<typeof SynthesisDecisionSchema>;
```

### 2. Blind Parallel Fan-Out & Deterministic Security Veto Arbitrator
```typescript
export interface LlmRunner {
  generateStructured<T>(args: {
    tier: (typeof MODEL_ROUTING)[keyof typeof MODEL_ROUTING];
    system: string;
    user: string;
    schema: z.ZodType<T>;
    timeoutMs: number;
  }): Promise<{ data: T; inputTokens: number; outputTokens: number }>;
}

const EvidencePackSchema = z.object({
  problemStatement: z.string(),
  verifiedFacts: z.array(z.object({ ref: z.string(), snippet: z.string().max(400) })).min(1).max(25),
  constraints: z.array(z.string()).max(15),
});

export async function runMultiAgentDebate(
  llm: LlmRunner,
  rawContext: string,
  proposalQuestion: string,
): Promise<{ decision: SynthesisDecision; ballots: AgentBallot[]; totalTokens: number }> {
  let totalTokens = 0;

  // Stage 1: Fast Scout compresses raw context once so downstream agents never re-read 100k tokens.
  const scoutRes = await llm.generateStructured({
    tier: MODEL_ROUTING.scout,
    system: "Extract only verifiable file:line facts and hard system constraints. Zero speculation.",
    user: `Question:\n${proposalQuestion}\n\nRepository Context:\n${rawContext}`,
    schema: EvidencePackSchema,
    timeoutMs: 20_000,
  });
  totalTokens += scoutRes.inputTokens + scoutRes.outputTokens;
  const compactBrief = JSON.stringify(scoutRes.data);

  // Stage 2: Blind parallel evaluation — panelists see ONLY compactBrief, never each other's drafts.
  const rolePrompts: Array<{ role: AgentBallot["role"]; tier: (typeof MODEL_ROUTING)[keyof typeof MODEL_ROUTING]; focus: string }> = [
    { role: "advocate", tier: MODEL_ROUTING.advocate, focus: "Design the simplest production architecture solving the problem within stated constraints." },
    { role: "skeptic", tier: MODEL_ROUTING.skeptic, focus: "Attack concurrency races, p99 latency cliffs, partial failure states, and hidden coupling." },
    { role: "securityVeto", tier: MODEL_ROUTING.securityVeto, focus: "Audit authz bypass, tenant leakage, injection, irreversible data loss, and DDL table locks. Issue VETO on any CRITICAL flaw." },
  ];

  const ballotResults = await Promise.all(
    rolePrompts.map((p) =>
      llm.generateStructured({
        tier: p.tier,
        system: `Role: ${p.role}. ${p.focus} Cite exact evidenceRef from EvidencePack for every finding.`,
        user: compactBrief,
        schema: AgentBallotSchema,
        timeoutMs: 35_000,
      }),
    ),
  );

  const ballots = ballotResults.map((r) => {
    totalTokens += r.inputTokens + r.outputTokens;
    return r.data;
  });

  // Deterministic hard veto rule: majority optimism NEVER overrides an unmitigated CRITICAL security/data-loss veto.
  const hardVetoes = ballots
    .filter((b) => b.role === "securityVeto" || b.stance === "VETO")
    .flatMap((b) => b.findings.filter((f) => f.severity === "CRITICAL").map((f) => `${b.role}:${f.id}`));

  // Stage 3: Frontier Synthesizer resolves conflicts and honors hard vetoes.
  const synthRes = await llm.generateStructured({
    tier: MODEL_ROUTING.synthesizer,
    system:
      "Arbitrate ballots objectively. If hardVetoes is non-empty, finalVerdict MUST be HARD_BLOCKED or REVISE_BEFORE_MERGE until every CRITICAL remediation is embedded in executionSteps.",
    user: JSON.stringify({ evidence: scoutRes.data, hardVetoes, ballots }),
    schema: SynthesisDecisionSchema,
    timeoutMs: 45_000,
  });
  totalTokens += synthRes.inputTokens + synthRes.outputTokens;

  const decision = synthRes.data;
  if (hardVetoes.length > 0 && decision.finalVerdict === "PROCEED") {
    decision.finalVerdict = "REVISE_BEFORE_MERGE";
    decision.activeVetoes = hardVetoes;
  }
  return { decision, ballots, totalTokens };
}
```

## Hard Rules (NEVER)
1. **NEVER** expose the Advocate's draft to the Skeptic or Security Veto agent during initial ballot generation — run panel roles concurrently from the neutral Scout `EvidencePack` to prevent anchoring bias.
2. **NEVER** allow simple majority vote (`2 APPROVE vs 1 VETO`) to override a `CRITICAL` security, authz, or irreversible data-loss veto without mandatory remediation gates.
3. **NEVER** feed raw multi-file repository dumps into all 5 agents when a single fast-tier Scout pass can emit a verified `< 3,000`-token `EvidencePack`.
4. **NEVER** accept debate findings lacking a concrete `evidenceRef` (`file:line`, schema constraint, or measured metric); discard ungrounded hypothetical complaints.
5. **NEVER** run unbounded multi-round debate loops (`> 2` rounds); enforce per-agent timeouts (`AbortSignal`) and a hard token ceiling per orchestration run.

## Verification Gate
- Unit-test the deterministic veto guard: inject `[Advocate: APPROVE, Skeptic: APPROVE, SecurityVeto: VETO (CRITICAL)]` and assert `finalVerdict !== "PROCEED"` even if the Synthesizer LLM hallucinates approval.
- Log token telemetry across all 5 roles and verify total token consumption is at least `55-60%` lower than running 5 homogeneous frontier-model calls on raw context.
- Confirm parallel execution wall-clock latency equals `Scout + max(Advocate, Skeptic, SecurityVeto) + Synthesizer` rather than the sequential sum of 5 calls.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
