---
name: "zero-dep-cli-tool-design"
description: "Use when building fast (<50ms cold start) Node.js 20+ developer CLI tools. Enforces zero runtime dependencies, native util.parseArgs, NO_COLOR/TTY discipline, stdout-only JSON/SARIF payloads, stderr logging, and semantic POSIX exit codes."
version: "1.0.0"
category: "10-architecture-dx-oss"
tags: ["cli", "nodejs", "developer-experience", "zero-dependency", "sarif", "posix"]
globs: ["**/bin/**/*", "**/*.mjs", "**/*.ts", "**/package.json"]
---

# Zero-Dependency, Sub-50ms Developer CLI Design

## When to Activate
Activate this skill when building `npx`-runnable developer CLIs, code scanners, generators, linters, or DevOps command-line tools in Node.js 20+ where instant cold start (`< 50ms`), zero supply-chain bloat, clean Unix pipe composability (`| jq`), and GitHub Actions SARIF integration matter.

## Why Default LLM Output Fails
1. **Bloated dependency trees destroy `npx` cold start:** Pulling in `commander` / `yargs`, `chalk`, `ora`, `inquirer`, and `axios` drags 60+ transitive npm packages into a 200-line CLI, adding 2–5 seconds to `npx` downloads and continuous Dependabot noise when Node.js 20+ ships `util.parseArgs`, `util.styleText`, and `fetch` natively.
2. **Polluting `stdout` breaks `| jq` pipes:** Printing banners, spinners, or `"Scanning 42 files..."` via `console.log()` corrupts `my-cli check --json | jq .`, forcing brittle sed/grep workarounds in CI.
3. **ANSI escape garbage in logs & `NO_COLOR` violations:** Hardcoding `\x1b[32m` emits unreadable escape sequences in GitHub Actions logs, file redirects (`> report.txt`), and `NO_COLOR=1` terminals.
4. **Opaque errors & wrong exit codes:** Exiting `0` on failure or printing `"Error: Invalid config"` without telling the developer **Where**, **Why**, and **How to Fix**, or hanging forever on interactive prompts inside CI (`CI=true`).

## Production Patterns

### 1. Native `node:util` `parseArgs`, `NO_COLOR`-Safe Styling & Strict Stream Separation
Keep `dependencies: {}` empty in `package.json`. Route all human diagnostics/progress to `process.stderr`, keep `process.stdout` strictly for machine-parseable output, and honor `NO_COLOR`, `--no-color`, `TERM=dumb`, and `stream.isTTY`.

```mjs
#!/usr/bin/env node
import { parseArgs } from 'node:util';
import fs from 'node:fs';

export const EXIT = Object.freeze({ OK: 0, FINDINGS: 1, USAGE: 2 });

export function createStyler(stream, forceNoColor = false) {
  const enabled =
    !forceNoColor &&
    process.env.NO_COLOR === undefined &&
    process.env.TERM !== 'dumb' &&
    Boolean(stream?.isTTY);

  const wrap = (open, close) => (text) => (enabled ? `\x1b[${open}m${text}\x1b[${close}m` : String(text));
  return {
    bold: wrap(1, 22),
    red: wrap(31, 39),
    green: wrap(32, 39),
    dim: wrap(2, 22),
  };
}

export function printActionableError(styler, { where, why, fix }) {
  process.stderr.write(
    [
      `${styler.red(styler.bold('error:'))} ${why}`,
      `  ${styler.dim('where:')} ${where}`,
      `  ${styler.dim('fix:')}   ${fix}`,
      '',
    ].join('\n'),
  );
}

export function runCli(argv = process.argv.slice(2)) {
  let parsed;
  try {
    parsed = parseArgs({
      args: argv,
      allowPositionals: true,
      strict: true,
      options: {
        json: { type: 'boolean', default: false },
        sarif: { type: 'boolean', default: false },
        'no-color': { type: 'boolean', default: false },
        help: { type: 'boolean', short: 'h', default: false },
        version: { type: 'boolean', short: 'v', default: false },
      },
    });
  } catch (err) {
    const s = createStyler(process.stderr);
    printActionableError(s, {
      where: `CLI arguments (${argv.join(' ')})`,
      why: err instanceof Error ? err.message : String(err),
      fix: 'Run `acme-lint --help` to view supported flags and subcommands.',
    });
    return EXIT.USAGE;
  }

  const { values, positionals } = parsed;
  const errStyle = createStyler(process.stderr, values['no-color']);

  if (values.version) {
    process.stdout.write('1.0.0\n');
    return EXIT.OK;
  }
  if (values.help || positionals.length === 0) {
    process.stdout.write(
      'Usage: acme-lint <target-dir> [--json] [--sarif] [--no-color]\n\nExit codes: 0 ok, 1 findings, 2 usage error\n',
    );
    return positionals.length === 0 && !values.help ? EXIT.USAGE : EXIT.OK;
  }

  const target = positionals[0];
  if (!fs.existsSync(target)) {
    printActionableError(errStyle, {
      where: target,
      why: 'Target path does not exist on disk.',
      fix: `Pass an existing directory or file, e.g. \`acme-lint ./src --json\`.`,
    });
    return EXIT.USAGE;
  }

  process.stderr.write(`${errStyle.dim(`Scanning ${target}...`)}\n`);
  const findings = []; // populate domain findings here

  if (values.sarif) {
    process.stdout.write(`${JSON.stringify(toSarifReport('acme-lint', '1.0.0', findings), null, 2)}\n`);
  } else if (values.json) {
    process.stdout.write(`${JSON.stringify({ ok: findings.length === 0, count: findings.length, findings }, null, 2)}\n`);
  } else {
    process.stdout.write(`${ createStyler(process.stdout, values['no-color']).green('OK')} 0 issues in ${target}\n`);
  }

  return findings.length > 0 ? EXIT.FINDINGS : EXIT.OK;
}
```

### 2. GitHub Code Scanning SARIF 2.1.0 Serializer
Emit standard SARIF 2.1.0 on `--sarif` so any zero-dep CLI plugs directly into `github/codeql-action/upload-sarif` for inline pull-request annotations.

```mjs
export function toSarifReport(toolName, version, findings) {
  return {
    $schema: 'https://json.schemastore.org/sarif-2.1.0.json',
    version: '2.1.0',
    runs: [
      {
        tool: { driver: { name: toolName, version, rules: [] } },
        results: findings.map((f) => ({
          ruleId: f.ruleId,
          level: f.severity === 'error' ? 'error' : 'warning',
          message: { text: f.message },
          locations: [
            {
              physicalLocation: {
                artifactLocation: { uri: f.file },
                region: { startLine: f.line || 1 },
              },
            },
          ],
        })),
      },
    ],
  };
}
```

## Hard Rules (NEVER)
- **NEVER** write progress logs, banners, warnings, or debug diagnostics to `process.stdout`; reserve `stdout` strictly for primary output so `--json | jq .` and `--sarif > out.sarif` always parse cleanly.
- **NEVER** emit ANSI color codes when `NO_COLOR` is set (even to an empty string check per spec, or any defined value), `--no-color` is passed, `TERM === 'dumb'`, or `!stream.isTTY`.
- **NEVER** block on interactive `stdin` prompts when `!process.stdin.isTTY` or `process.env.CI` is truthy; fail fast with exit code `2` and the exact flag needed.
- **NEVER** use `process.exit()` deep inside library helpers; return semantic exit codes (`0`, `1`, `2`) from `runCli()` and set `process.exitCode` at the top-level entrypoint so stdout buffers flush completely.
- **NEVER** add runtime npm dependencies for argument parsing, terminal colors, recursive directory walking (`fs.readdirSync(dir, { recursive: true })`), or HTTP (`fetch`).

## Verification Gate
1. Verify `"dependencies"` in `package.json` is absent or `{}` and cold-start `time node bin/cli.mjs --version` finishes in `< 50ms`.
2. Run `NO_COLOR=1 node bin/cli.mjs ./src | cat` and confirm zero `\x1b[` bytes exist in output.
3. Run `node bin/cli.mjs ./src --json | node -e 'JSON.parse(fs.readFileSync(0, "utf8"))'` and confirm valid JSON on `stdout` plus exit code `2` on unknown flags (`--bogus`).

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
