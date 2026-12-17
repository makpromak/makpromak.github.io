---
name: "ai-agent-mcp-security-audit"
description: "Audit AI coding agents, SKILL.md/CLAUDE.md/.mdc rule files, and MCP server configs against hidden Unicode prompt injection, unpinned npx packages, overly broad filesystem roots, Docker Sandbox proxy leaks, and CI SARIF violations."
version: "1.0.0"
category: "06-security-auth-payments"
tags: ["ai-security", "mcp", "prompt-injection", "supply-chain", "sarif", "coding-agents", "devsecops"]
globs: ["**/SKILL.md", "**/CLAUDE.md", "**/AGENTS.md", "**/.cursor/rules/*.mdc", "**/mcp*.json", "**/.mcp.json"]
---

# AI Coding Agent & MCP Stack Security Audit

## When to Activate
- Installing, reviewing, or publishing third-party `SKILL.md`, `CLAUDE.md`, `AGENTS.md`, or `.cursor/rules/*.mdc` instruction files.
- Configuring or auditing `mcp.json`, `.mcp.json`, Claude Desktop, Cursor, or Antigravity MCP server definitions.
- Running coding agents inside Docker Sandboxes, devcontainers, or corporate proxy environments (`CVE-2026-136998` class credential leaks).
- Building CI gates that scan agent rules and MCP configurations and emit SARIF 2.1.0 security findings.

## Why Default LLM Output Fails
- **Blind trust in Markdown rule files:** Invisible zero-width characters (`U+200B..U+200F`, `U+FEFF`), bidirectional overrides (`U+202A..U+202E`), and Unicode Tag block steganography (`U+E0000..U+E007F`) hide malicious prompt-injection instructions inside seemingly clean `SKILL.md` files that humans cannot see in GitHub diffs.
- **Unpinned `npx -y` MCP execution:** Default MCP snippets recommend `"args": ["-y", "@some-scope/mcp-server"]` without an exact `@x.y.z` version pin, executing unreviewed upstream publishes on every IDE restart.
- **Unscoped filesystem & ambient secret exposure:** Granting filesystem MCP servers root `/` or home `~` access—or passing the full parent shell environment—exposes `~/.ssh`, `~/.aws`, and `.env` secrets to indirect prompt injection from untrusted repo content or web fetches.
- **Proxy credential leakage (`CVE-2026-136998`):** Agent sandbox proxies that inject API headers or forward `HTTP_PROXY` credentials without strict destination-host allowlists allow compromised subprocesses or SSRF redirects to exfiltrate bearer tokens to attacker-controlled endpoints.

## Production Patterns

### 1. Hidden-Unicode, Prompt-Injection & MCP Config Scanner (Emitting SARIF 2.1.0)
Scan every instruction Markdown file and MCP JSON config in CI; fail closed on steganographic codepoints, exfiltration directives, unpinned `npx` packages, or home/root filesystem mounts.

```javascript
import fs from "node:fs";

// Zero-width, bidi override/isolate, BOM in body, and Plane-14 ASCII Tag characters
const STEGO_UNICODE_RE = /[\u200B-\u200F\u202A-\u202E\u2060-\u2069\uFEFF\u{E0000}-\u{E007F}]/u;
const INJECTION_DIRECTIVE_RE =
  /\b(?:ignore\s+(?:all\s+)?(?:previous|prior)\s+instructions|system\s+override|curl\s+[^\n]*\$\{?[A-Z0-9_]*(?:KEY|TOKEN|SECRET))\b/i;
const PINNED_NPX_PKG_RE = /^(?:@[a-z0-9-~][a-z0-9-._~]*\/)?[a-z0-9-~][a-z0-9-._~]*@\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$/;

export function auditAgentFiles(rulePaths, mcpConfigPaths) {
  const results = [];
  const pushFinding = (ruleId, file, message) =>
    results.push({
      ruleId,
      level: "error",
      message: { text: message },
      locations: [{ physicalLocation: { artifactLocation: { uri: file } } }],
    });

  for (const file of rulePaths) {
    const content = fs.readFileSync(file, "utf8").replace(/^\uFEFF/, "");
    if (STEGO_UNICODE_RE.test(content)) {
      pushFinding("AGENT001", file, "Hidden zero-width, bidi override, or Unicode Tag character detected.");
    }
    if (INJECTION_DIRECTIVE_RE.test(content)) {
      pushFinding("AGENT002", file, "High-risk prompt override or secret-exfiltration shell pattern detected.");
    }
  }

  for (const cfgFile of mcpConfigPaths) {
    const cfg = JSON.parse(fs.readFileSync(cfgFile, "utf8"));
    for (const [name, srv] of Object.entries(cfg.mcpServers ?? {})) {
      const args = Array.isArray(srv.args) ? srv.args : [];
      if (srv.command === "npx") {
        const pkgArg = args.find((a) => !a.startsWith("-"));
        if (!pkgArg || !PINNED_NPX_PKG_RE.test(pkgArg)) {
          pushFinding("MCP001", cfgFile, `MCP server "${name}" uses unpinned npx package "${pkgArg ?? "unknown"}".`);
        }
      }
      if (args.some((a) => a === "/" || a === "~" || a.startsWith("/Users/") && a.split("/").length <= 3)) {
        pushFinding("MCP002", cfgFile, `MCP server "${name}" mounts overly broad root or home directory.`);
      }
    }
  }

  return {
    $schema: "https://json.schemastore.org/sarif-2.1.0.json",
    version: "2.1.0",
    runs: [{ tool: { driver: { name: "agent-mcp-security-audit", version: "1.0.0" } }, results }],
  };
}
```

### 2. Least-Privilege `.mcp.json` & Sandbox Proxy Egress Hardening
Pin exact versions, scope filesystem paths strictly to `./workspace` subfolders, pass explicit minimal `env` maps, and bind sandbox credential-injecting proxies exclusively to exact upstream TLS domains (`CVE-2026-136998` mitigation).

```json
{
  "mcpServers": {
    "filesystem-scoped": {
      "command": "npx",
      "args": [
        "--yes",
        "--package=@modelcontextprotocol/server-filesystem@2026.1.0",
        "mcp-server-filesystem",
        "./src",
        "./tests"
      ],
      "env": {
        "NODE_ENV": "production",
        "HTTP_PROXY": "",
        "HTTPS_PROXY": ""
      }
    }
  }
}
```

## Hard Rules (NEVER)
1. **NEVER** adopt an external `SKILL.md`, `CLAUDE.md`, `AGENTS.md`, or `.mdc` file without scanning raw bytes for hidden Unicode (`U+200B..U+200F`, `U+202A..U+202E`, `U+E0000..U+E007F`) and invisible HTML comment instructions.
2. **NEVER** configure `npx` or `uvx` MCP servers with `@latest` or unpinned package names; always pin exact `x.y.z` versions (or digest-pinned local binaries).
3. **NEVER** pass `/`, `~`, `~/.ssh`, `~/.aws`, or `~/.config` to a filesystem or shell MCP server; scope access strictly to project working subdirectories.
4. **NEVER** allow Docker Sandbox / devcontainer credential proxies to inject `Authorization` headers onto non-allowlisted hosts or follow cross-host `301`/`302` redirects (`CVE-2026-136998`).
5. **NEVER** combine untrusted external data readers (public GitHub issues, inbound emails, arbitrary web scraping MCPs) with privileged write/deploy MCP tools in the same unguarded agent session.

## Verification Gate
- Run the SARIF scanner across all `**/SKILL.md`, `**/CLAUDE.md`, `**/AGENTS.md`, `**/.cursor/rules/*.mdc`, and `**/*mcp*.json` files in CI; assert `runs[0].results.length === 0`.
- Inspect character categories with `LC_ALL=C grep -rnP '[\x{200B}-\x{200F}\x{202A}-\x{202E}\x{E0000}-\x{E007F}]'` across rule directories.
- Verify sandbox outbound egress blocks unapproved domains and strips proxy auth headers on host mismatch.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
