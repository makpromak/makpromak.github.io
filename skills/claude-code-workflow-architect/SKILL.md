---
name: "claude-code-workflow-architect"
description: "Design lean CLAUDE.md and AGENTS.md repositories under 16KB using progressive context disclosure, git worktree isolation for parallel coding agents, and deterministic PreToolUse/PostToolUse verification hooks."
version: "1.0.0"
category: "01-ai-agents-mcp"
tags: ["claude-code", "agents-md", "git-worktree", "context-engineering", "hooks", "agent-dx"]
globs: ["CLAUDE.md", "AGENTS.md", ".claude/**/*", ".agents/**/*", "docs/00-index.md"]
---

# Agentic Repository & CLAUDE.md Workflow Architecture

## When to Activate
Activate this skill when bootstrapping or refactoring `CLAUDE.md`, `AGENTS.md`, `GEMINI.md`, `.claude/settings.json` hooks, `.agents/skills/` hierarchies, progressive documentation trees, or parallel multi-agent `git worktree` development workflows.

## Why Default LLM Output Fails
- **Monolithic root prompt bloat:** Teams dump 60 KB of architecture essays, API tables, and style guides into `CLAUDE.md`. Every turn pays the full token tax while middle-context attention dilution causes the agent to ignore critical safety rules.
- **Divergent instruction drift:** Maintaining separate copies of `CLAUDE.md`, `AGENTS.md`, and `.cursorrules` guarantees contradictory commands within weeks as engineers update one file and forget the others.
- **Prose wishes instead of deterministic hooks:** Writing "ALWAYS run typecheck and never edit `.env`" in prose fails under long-horizon context compaction; only exit-code `2` tool hooks deterministically block unsafe edits and enforce checks.
- **Shared working-tree collisions:** Running 2+ coding agents concurrently in one working copy causes `.git/index.lock` crashes, interleaved uncommitted diffs, port clashes, and corrupted `.next` / `dist` build artifacts.

## Production Patterns

### 1. Canonical `<16KB` Root Brain + Progressive Disclosure + Worktree Isolation
Keep `CLAUDE.md` strictly under `16 KB` (`< 180 lines`) containing only universal build/test commands, repository map pointers, and non-negotiable invariants. Symlink `AGENTS.md -> CLAUDE.md` and `GEMINI.md -> CLAUDE.md`, and route domain depth through `docs/00-index.md` and `.agents/skills/*/SKILL.md`.

```bash
#!/usr/bin/env bash
# scripts/agent-worktree.sh — Spawn an isolated parallel worktree with deterministic port offset
set -euo pipefail

TASK_SLUG="${1:?Usage: scripts/agent-worktree.sh <task-slug> [base-branch]}"
BASE_BRANCH="${2:-main}"
REPO_ROOT="$(git rev-parse --show-toplevel)"
REPO_NAME="$(basename "$REPO_ROOT")"
WT_DIR="$(dirname "$REPO_ROOT")/${REPO_NAME}-wt-${TASK_SLUG}"
BRANCH_NAME="feat/${TASK_SLUG}"

# Enforce single-source root instructions before branching
for alias_file in AGENTS.md GEMINI.md; do
  if [[ -f "${REPO_ROOT}/CLAUDE.md" && ! -L "${REPO_ROOT}/${alias_file}" ]]; then
    ln -sf CLAUDE.md "${REPO_ROOT}/${alias_file}"
  fi
done

ROOT_BYTES="$(wc -c < "${REPO_ROOT}/CLAUDE.md" | tr -d ' ')"
if (( ROOT_BYTES > 16384 )); then
  echo "ERROR: CLAUDE.md is ${ROOT_BYTES} bytes (>16384 cap). Move domain rules to .agents/skills/." >&2
  exit 1
fi

git worktree add -b "$BRANCH_NAME" "$WT_DIR" "$BASE_BRANCH"

# Derive a deterministic dev port (3100..3899) from slug hash so parallel agents never collide
HASH_HEX="$(printf '%s' "$TASK_SLUG" | shasum -a 256 | cut -c1-4)"
PORT_OFFSET=$(( 16#${HASH_HEX} % 800 ))
DEV_PORT=$(( 3100 + PORT_OFFSET ))

cat > "${WT_DIR}/.env.agent.local" <<EOF
PORT=${DEV_PORT}
AGENT_WORKTREE_SLUG=${TASK_SLUG}
EOF

echo "Ready: worktree=${WT_DIR} branch=${BRANCH_NAME} port=${DEV_PORT}"
```

Pair the lean root `CLAUDE.md` with a router table in `docs/00-index.md` so agents load only the 1-2 files relevant to their current task:

```markdown
# Repository Context Router (Load On Demand Only)

| Task Domain | Read Before Editing | Verification Command |
| :--- | :--- | :--- |
| Database & Migrations | `docs/db-invariants.md`, `.agents/skills/db/SKILL.md` | `pnpm db:check` |
| Auth & Billing Webhooks | `docs/security-boundaries.md` | `pnpm test --filter auth` |
| UI & Design Tokens | `docs/design-tokens.md` | `pnpm typecheck && pnpm test:a11y` |
```

### 2. Deterministic `PreToolUse` & `PostToolUse` Guardrail Hooks (Exit Code `2`)
Configure `.claude/settings.json` to invoke a zero-dependency Node verification script that blocks secret/migration tampering (`exit 2` surfaces `stderr` directly back to the model as a hard block) and runs fast file-scoped checks after edits.

```javascript
#!/usr/bin/env node
// scripts/agent-hook-guard.mjs — Wire into PreToolUse (Edit|Write|MultiEdit) & PostToolUse
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";

const event = JSON.parse(fs.readFileSync(0, "utf8"));
const hookName = event.hook_event_name ?? "";
const filePath = event.tool_input?.file_path ?? event.tool_input?.path ?? "";
const relPath = filePath ? path.relative(process.cwd(), path.resolve(filePath)) : "";

const PROTECTED_PATTERNS = [
  /^\.env($|\.(?!example$))/,
  /^private\//,
  /\.pem$|\.key$/,
  /^drizzle\/migrations\/.*_applied\.sql$/,
];

if (hookName === "PreToolUse" && relPath) {
  if ( relPath.startsWith("..") || PROTECTED_PATTERNS.some((re) => re.test(relPath)) ) {
    process.stderr.write(
      `BLOCKED BY HOOK: "${relPath}" is protected. Edit .env.example or create a new migration instead.\n`,
    );
    process.exit(2);
  }
}

if (hookName === "PostToolUse" && /\.(ts|tsx)$/.test(relPath) && fs.existsSync(relPath)) {
  try {
    execFileSync("npx", ["tsc", "--noEmit", "--pretty", "false"], {
      stdio: ["ignore", "pipe", "pipe"],
      timeout: 25_000,
    });
  } catch (err) {
    const out = Buffer.concat([err.stdout ?? Buffer.alloc(0), err.stderr ?? Buffer.alloc(0)])
      .toString("utf8")
      .split("\n")
      .slice(0, 25)
      .join("\n");
    process.stderr.write(`TYPECHECK FAILED after editing ${relPath}:\n${out}\n`);
    process.exit(2);
  }
}
```

## Hard Rules (NEVER)
1. **NEVER** allow root `CLAUDE.md` to exceed `16,384` bytes (`16 KB`) — extract domain playbooks into `.agents/skills/<slug>/SKILL.md` or `docs/` indexed via `docs/00-index.md`.
2. **NEVER** maintain duplicate hand-edited `CLAUDE.md`, `AGENTS.md`, and `GEMINI.md` files; keep one canonical file and symlink the aliases.
3. **NEVER** run parallel coding agents inside the same git working directory; isolate every concurrent feature or subagent batch in its own `git worktree` with isolated dev ports.
4. **NEVER** rely solely on prose instructions for secret protection, locked migrations, or type safety when a deterministic `PreToolUse` / `PostToolUse` hook (`exit 2`) can enforce the invariant automatically.
5. **NEVER** instruct agents to load every file in `docs/` at session startup; enforce on-demand progressive loading matched strictly to the active task scope.

## Verification Gate
- Run `wc -c CLAUDE.md` and confirm byte count is `< 16384`, and `readlink AGENTS.md` resolves cleanly to `CLAUDE.md`.
- Pipe a simulated `PreToolUse` payload targeting `.env.production` into `node scripts/agent-hook-guard.mjs` and assert exit code `2` with a clear `stderr` remediation message.
- Verify every path listed in `docs/00-index.md` and `.agents/skills/*/SKILL.md` resolves to an existing file on disk (`0` broken links).
- Spawn a test worktree via `scripts/agent-worktree.sh` and confirm clean isolation (`git worktree list`) and cleanup (`git worktree remove`).

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
