---
name: "mcp-server-architect"
description: "Architect production TypeScript and Python Model Context Protocol (MCP) servers over stdio and Streamable HTTP with strict Zod/Pydantic bounds, stdout purity, pagination caps, and recoverable isError tool responses."
version: "1.0.0"
category: "01-ai-agents-mcp"
tags: ["mcp", "model-context-protocol", "json-rpc", "typescript", "fastmcp", "tool-calling"]
globs: ["**/*mcp*/**/*.ts", "**/*mcp*/**/*.py", "**/mcp*.ts", "**/mcp*.py"]
---

# Production MCP Server Architecture (TypeScript & Python)

## When to Activate
Activate this skill when creating, refactoring, or auditing Model Context Protocol (MCP) servers, custom agent tools, resource providers, or Streamable HTTP / `stdio` JSON-RPC 2.0 bridges in TypeScript (`@modelcontextprotocol/sdk`) or Python (`mcp` / `FastMCP`).

## Why Default LLM Output Fails
- **Corrupted `stdio` framing:** Default generated code leaves `console.log()`, `dotenv` startup banners, or Python `print()` statements intact. Over `stdio`, file descriptor `1` (`stdout`) belongs exclusively to newline-delimited JSON-RPC 2.0 frames; a single stray log byte breaks host JSON parsing and terminates the server session.
- **Deprecated dual-endpoint HTTP+SSE:** LLMs trained on early MCP drafts scaffold legacy `/sse` + `/messages` split transports instead of the current single-endpoint **Streamable HTTP** (`/mcp` with `Mcp-Session-Id` header management and stateless serverless compatibility).
- **Context-window bombs:** Tools return raw database dumps, full recursive directory trees, or 2 MB API payloads without pagination cursors or character budgets, instantly exhausting the calling agent's context window.
- **Protocol crashes instead of agent recovery:** Throwing unhandled JS/Python exceptions emits JSON-RPC `-32603 Internal error`, halting multi-step agent execution instead of returning `{ isError: true }` with actionable self-correction instructions.
- **Unbounded schemas & path traversal:** Using permissive `z.string()` without `.max()`, regex constraints, or canonical root containment lets prompt-injected agents read outside workspace boundaries or trigger denial-of-service queries.

## Production Patterns

### 1. TypeScript `McpServer` (`stdio`) with Strict Bounds, Containment & Output Caps
```typescript
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { z } from "zod";
import fs from "node:fs/promises";
import path from "node:path";

const WORKSPACE_ROOT = path.resolve(process.env.WORKSPACE_ROOT ?? process.cwd());
const MAX_OUTPUT_CHARS = 24_000;

// Route every diagnostic log to stderr; never touch stdout on stdio transport.
const logStderr = (level: "INFO" | "WARN" | "ERROR", msg: string, meta?: unknown) => {
  process.stderr.write(JSON.stringify({ ts: new Date().toISOString(), level, msg, meta }) + "\n");
};

function resolveContainedPath(relativePath: string): string {
  const resolved = path.resolve(WORKSPACE_ROOT, relativePath);
  if (resolved !== WORKSPACE_ROOT && !resolved.startsWith(WORKSPACE_ROOT + path.sep)) {
    throw new Error(`Path "${relativePath}" escapes allowed workspace root.`);
  }
  return resolved;
}

function capToolOutput(text: string, nextHint: string): string {
  if (text.length <= MAX_OUTPUT_CHARS) return text;
  const head = text.slice(0, MAX_OUTPUT_CHARS);
  return `${head}\n\n[TRUNCATED: returned ${MAX_OUTPUT_CHARS} of ${text.length} chars. ${nextHint}]`;
}

const server = new McpServer({ name: "repo-inspector-mcp", version: "1.0.0" });

server.tool(
  "read_file_slice",
  "Read a bounded line range from a workspace file. Use startLine/maxLines to paginate large files.",
  {
    relativePath: z.string().min(1).max(512).describe("Workspace-relative POSIX file path"),
    startLine: z.number().int().min(1).max(200_000).default(1),
    maxLines: z.number().int().min(1).max(400).default(150),
  },
  async ({ relativePath, startLine, maxLines }, extra) => {
    try {
      const target = resolveContainedPath(relativePath);
      const raw = await fs.readFile(target, { encoding: "utf8", signal: extra.signal });
      const allLines = raw.split(/\r?\n/);
      const endLine = Math.min(allLines.length, startLine + maxLines - 1);
      const slice = allLines
        .slice(startLine - 1, endLine)
        .map((line, idx) => `${startLine + idx}: ${line}`)
        .join("\n");
      const hasMore = endLine < allLines.length;
      const footer = hasMore ? `\n\n[Next page: call read_file_slice with startLine=${endLine + 1}]` : "";
      return {
        content: [{
          type: "text",
          text: capToolOutput(
            `File: ${relativePath} (lines ${startLine}-${endLine} of ${allLines.length})\n${slice}${footer}`,
            `Reduce maxLines or advance startLine past ${startLine}.`,
          ),
        }],
      };
    } catch (err) {
      const message = err instanceof Error ? err.message : String(err);
      logStderr("WARN", "read_file_slice recoverable failure", { relativePath, message });
      return {
        isError: true,
        content: [{
          type: "text",
          text: `Cannot read "${relativePath}": ${message}. Verify the path via list_files before retrying.`,
        }],
      };
    }
  },
);

const transport = new StdioServerTransport();
server.connect(transport)
  .then(() => logStderr("INFO", "MCP stdio server connected", { root: WORKSPACE_ROOT }))
  .catch((err) => { logStderr("ERROR", "Fatal MCP startup failure", { error: String(err) }); process.exit(1); });
```

### 2. Python `FastMCP` Streamable HTTP Server with Cursor Pagination & `stderr` Logging
```python
from __future__ import annotations
import base64
import json
import logging
import sys
from typing import Annotated
from mcp.server.fastmcp import FastMCP
from pydantic import Field

# Force root and third-party loggers onto stderr before importing noisy libraries.
logging.basicConfig(level=logging.INFO, stream=sys.stderr, format="%(asctime)s %(levelname)s %(name)s %(message)s")
mcp = FastMCP("orders-analytics", stateless_http=True)

def encode_cursor(offset: int) -> str:
    return base64.urlsafe_b64encode(json.dumps({"o": offset}).encode()).decode()

def decode_cursor(cursor: str | None) -> int:
    if not cursor:
        return 0
    offset = int(json.loads(base64.urlsafe_b64decode(cursor.encode()).decode()).get("o", 0))
    if offset < 0 or offset > 100_000:
        raise ValueError("Cursor offset out of bounds (0..100000).")
    return offset

@mcp.tool(description="Search recent customer orders by status with opaque cursor pagination.")
async def search_orders(
    status: Annotated[str, Field(pattern=r"^(pending|paid|failed|refunded)$")],
    limit: Annotated[int, Field(ge=1, le=50, description="Rows per page (max 50)")] = 20,
    cursor: Annotated[str | None, Field(max_length=128)] = None,
) -> str:
    try:
        offset = decode_cursor(cursor)
    except Exception as exc:
        return json.dumps({"error": f"Invalid cursor: {exc}", "recovery": "Omit cursor to restart from page 1."})

    rows = [{"order_id": f"ord_{offset + i}", "status": status, "cents": 4900} for i in range(limit + 1)]
    page, has_next = rows[:limit], len(rows) > limit
    return json.dumps({"items": page, "count": len(page), "nextCursor": encode_cursor(offset + limit) if has_next else None})

if __name__ == "__main__":
    mcp.run(transport="streamable-http") # Or transport="stdio" for local subprocess hosts
```

## Hard Rules (NEVER)
1. **NEVER** write to `stdout` (`console.log`, `process.stdout.write`, Python `print`, or `dotenv` debug banners) in any MCP server that supports `stdio` transport.
2. **NEVER** expose unbounded string, array, or integer tool parameters — enforce `.max()`, regex enums, numeric `.min()/.max()`, and `additionalProperties: false`.
3. **NEVER** allow raw tool output to exceed `24,000` characters without deterministic truncation and an explicit pagination or filtering continuation hint.
4. **NEVER** pass user/agent-supplied file paths, SQL identifiers, or shell fragments without canonical root containment (`path.resolve` prefix check) or parameterized queries; avoid `child_process.exec` with shell interpolation (`execFile` with explicit argv array only).
5. **NEVER** throw raw unhandled exceptions for domain errors (missing entity, bad filter, rate limit); return `isError: true` with concrete instructions the LLM can act on in its next turn.

## Verification Gate
- Pipe a `tools/list` and `tools/call` JSON-RPC 2.0 request directly into the `stdio` binary and assert every emitted line on `stdout` parses cleanly with `JSON.parse()` (`0` non-JSON lines).
- Test oversized responses (`> 50 KB` fixture) and verify the response length stays `<= MAX_OUTPUT_CHARS` with a valid pagination cursor or filter hint.
- Pass traversal payloads (`../../etc/passwd`), oversized strings, and invalid cursors to every tool and verify structured `isError: true` responses instead of process crashes or leaked files.
- Confirm tool names (`snake_case`, verb-first) and descriptions concisely specify *when* to call the tool, required preconditions, and pagination semantics.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
