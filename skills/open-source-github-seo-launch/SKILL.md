---
name: "open-source-github-seo-launch"
description: "Use when launching, documenting, or optimizing open-source GitHub repositories for GitHub Search, Google SEO, and AI-agent GEO discovery. Enforces keyword-frontloaded metadata, 20/20 GitHub topics, 60-second quickstarts, llms.txt, and clean releases."
version: "1.0.0"
category: "10-architecture-dx-oss"
tags: ["open-source", "github-seo", "geo", "developer-marketing", "llms-txt", "documentation"]
globs: ["**/README.md", "**/llms.txt", "**/CONTRIBUTING.md", "**/SECURITY.md"]
---

# Engineering Open-Source Repositories for GitHub Search, SEO & AI GEO

## When to Activate
Activate this skill when preparing an open-source GitHub repository launch, rewriting a developer `README.md`, configuring repository metadata/topics via `gh` CLI, or making an open-source library/CLI discoverable across GitHub Search, Google Search, and AI coding/answer engines (`GEO`: ChatGPT Search, Perplexity, Claude, Cursor).

## Why Default LLM Output Fails
1. **Opaque codenames & wasted GitHub About metadata:** Naming a repository `nebula-core` with the description `"A next-gen modular framework for modern developers"` has zero lexical overlap with real developer search queries (`mcp security scanner`, `claude code skills`, `pgvector hybrid rag`).
2. **Leaving 17 of 20 GitHub Topic slots empty:** GitHub indexes up to `20` repository topics directly into its search ranking graph and topic landing pages (`github.com/topics/<slug>`), yet most repos ship with `0–3` tags.
3. **Burying runnable value below marketing prose:** Placing 80 lines of abstract philosophy before showing how to run the tool causes developers evaluating 10 tabs to bounce within 8 seconds.
4. **Invisible to AI coding agents (`llms.txt` & `SKILL.md` missing):** Shipping prose-only docs without a structured root `llms.txt` index, copyable CLI commands, and clean semantic releases (`v1.0.0`) drops citation rates in LLM retrieval pipelines.

## Production Patterns

### 1. Automated GitHub Metadata, `<250-Char` Keyword Description & Full `20/20` Topics Sync
Frontload exact problem + ecosystem nouns in the GitHub `description` (`<= 250` chars) and populate all `20/20` lowercase hyphenated GitHub Topics (`^[a-z0-9][a-z0-9-]{0,49}$`), combining high-volume ecosystem head terms with high-intent niche queries.

```bash
#!/usr/bin/env bash
set -euo pipefail

OWNER_REPO="acme-oss/mcp-security-audit"

# 1. Set keyword-frontloaded About description (<250 chars) + canonical homepage
gh repo edit "$OWNER_REPO" \
  --description "Zero-dependency MCP & AI Agent SKILL.md security scanner CLI (Node.js 20+). Detects prompt injection, tool poisoning, SSRF, and secret exfiltration with SARIF 2.1.0 output for GitHub Code Scanning." \
  --homepage "https://github.com/${OWNER_REPO}#readme"

# 2. Populate all 20/20 GitHub Topic slots (strictly lowercase alphanumeric + hyphens, <=50 chars)
gh api -X PUT "repos/${OWNER_REPO}/topics" \
  -H "Accept: application/vnd.github+json" \
  --input - <<'JSON'
{
  "names": [
    "ai-agents",
    "mcp",
    "model-context-protocol",
    "claude-code",
    "cursor",
    "agent-skills",
    "prompt-injection",
    "llm-security",
    "ai-security",
    "static-analysis",
    "sast",
    "sarif",
    "github-actions",
    "devsecops",
    "cli",
    "nodejs",
    "typescript",
    "zero-dependency",
    "developer-tools",
    "open-source"
  ]
}
JSON
```

### 2. Above-the-Fold 60-Second Quickstart `README.md` + Root `llms.txt` for AI GEO
Structure the first 45 lines of `README.md` so both human engineers and LLM web retrievers extract **What it is**, **Exact 1-command runnable quickstart**, **Measurable proof**, and **Comparison table** immediately, paired with a machine-scannable root `llms.txt`.

````markdown
# mcp-security-audit — Static Security Scanner for MCP Servers & AI Agent Skills

[![CI](https://github.com/acme-oss/mcp-security-audit/actions/workflows/ci.yml/badge.svg)](https://github.com/acme-oss/mcp-security-audit/actions)
[![License: MIT](https://img.shields.io/badge/License-MIT-emerald.svg)](./LICENSE)

**`mcp-security-audit`** is a zero-dependency Node.js 20+ CLI and GitHub Action that scans Model Context Protocol (`MCP`) servers, `SKILL.md` files, and `CLAUDE.md` rules for prompt injection, hidden Unicode instructions, credential exfiltration, and unsafe shell execution in `< 40ms`.

## 60-Second Quickstart (Zero Install)

```bash
npx mcp-security-audit scan ./skills --sarif > audit.sarif
```

## Why Teams Switch

| Capability | Manual PR Review | Generic SAST | `mcp-security-audit` |
| :--- | :--- | :--- | :--- |
| Hidden Unicode / BiDi prompt injection | Misses invisible chars | Not scanned | Blocks (`SEC-001`) |
| `SKILL.md` & MCP tool-schema poisoning | Manual reading | Unsupported | AST + regex rules |
| Cold-start runtime & npm dependencies | N/A | 30s+, 100+ deps | `< 40ms`, `0` deps |
| GitHub Code Scanning (`SARIF 2.1.0`) | None | Paid tiers | Built-in `--sarif` |
````

```markdown
# mcp-security-audit (llms.txt)

> Zero-dependency CLI and GitHub Action for scanning MCP servers, SKILL.md files, and AI coding agent configs for prompt injection, secret leaks, and command-execution risks.

## Quick Commands
- Run instant audit: `npx mcp-security-audit scan .`
- Emit JSON for agents: `npx mcp-security-audit scan . --json`
- Emit SARIF 2.1.0 for CI: `npx mcp-security-audit scan . --sarif`

## Canonical Files
- [CLI Entrypoint](https://github.com/acme-oss/mcp-security-audit/blob/main/bin/cli.mjs): Zero-dep Node 20+ scanner CLI.
- [Rule Catalog](https://github.com/acme-oss/mcp-security-audit/blob/main/docs/rules.md): Full rule IDs, severities, and remediation examples.
```

## Hard Rules (NEVER)
- **NEVER** ship a repository with an empty GitHub About description, `< 15` GitHub Topics, or uppercase/underscored topic strings (GitHub API rejects anything outside `^[a-z0-9][a-z0-9-]{0,49}$`).
- **NEVER** publish a `README.md` whose first runnable terminal command appears below line 50 or fails on a clean machine without undocumented global state.
- **NEVER** commit internal scratch notes, private local paths (`/Users/...`), leaked tokens, dead badges, or non-English internal jargon into a public OSS git history.
- **NEVER** rely on bare git tags alone; publish an official GitHub Release (`gh release create v1.0.0 --title "..." --notes "..."`) so GitHub displays the green `Latest` release badge in the sidebar and notifies watchers.
- **NEVER** omit `LICENSE`, `SECURITY.md`, `CONTRIBUTING.md`, and `llms.txt` at repository root.

## Verification Gate
1. Query `gh api repos/<owner>/<repo> --jq '{description, homepage, topicsCount: (.topics | length)}'` and confirm `topicsCount == 20` and `description` is `90..250` characters.
2. Clone the repository fresh into an isolated `/tmp/oss-smoke-check` directory and execute every quickstart command in `README.md` verbatim (`exit 0`).
3. Scan the full tracked tree (`git grep`) to confirm zero private filesystem paths, zero broken relative Markdown links, and an active `v1.0.0+` GitHub Release.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
