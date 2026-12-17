---
name: "secrets-env-supply-chain"
description: "Eliminate secret leaks, misconfigured environment variables, static CI cloud keys, and npm/PyPI supply-chain attacks. Use when wiring Zod/Pydantic startup env validation, separating client/server env modules, configuring OIDC, or locking dependencies."
version: "1.0.0"
category: "06-security-auth-payments"
tags: ["secrets", "environment-variables", "supply-chain", "oidc", "zod", "ci-security", "devsecops"]
globs: ["**/env.ts", "**/config.py", "**/.gitignore", "**/.github/workflows/*.yml", "**/package.json"]
---

# Zero-Leak Secrets, Env Validation & Supply-Chain Hardening

## When to Activate
- Setting up environment variable loaders (`env.ts`, `config.py`), `.env.example` templates, or `.gitignore` rules.
- Separating browser-exposed (`NEXT_PUBLIC_*`, `VITE_*`) variables from privileged server-only credentials.
- Configuring GitHub Actions / GitLab CI cloud deployments (AWS, GCP, Azure, Vercel, npm publishing).
- Auditing `package.json`, `pnpm-workspace.yaml`, `pyproject.toml`, and CI install steps against dependency hijacking and malicious `postinstall` scripts.

## Why Default LLM Output Fails
- **Lazy `process.env.X!` crashes hours later in production:** Reading raw `process.env.STRIPE_SECRET_KEY!` deep inside a route handler lets a misconfigured deploy pass health checks and crash only when a real customer checks out.
- **Accidental client-bundle secret exposure:** Importing a shared `config.ts` containing both server secrets and `NEXT_PUBLIC_*` keys into a React Client Component risks bundling server configuration or failing only by luck of dead-code elimination.
- **Long-lived static cloud keys in GitHub Secrets:** Storing static `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` or `GCP_SA_KEY` JSON blobs in CI secrets creates permanent non-expiring blast radius instead of 15-minute keyless OIDC tokens.
- **Unrestricted `npm install` running arbitrary `postinstall` shell scripts:** Running `npm install` instead of `npm ci --ignore-scripts` (or pnpm without `onlyBuiltDependencies`) executes arbitrary attacker shell code from newly compromised transitive packages during CI builds (carrying access to CI environment variables).

## Production Patterns

### 1. Fail-Fast Server vs. Public Env Modules (`server-only` + Zod Startup Validation)
Split server secrets and public client config into separate modules. Enforce `import "server-only"` on the server module, validate every variable at boot, and report only variable names—never raw secret values—on failure.

```typescript
// src/env/server.ts
import "server-only";
import { z } from "zod";

const serverEnvSchema = z.object({
  NODE_ENV: z.enum(["development", "test", "production"]),
  DATABASE_URL: z.string().url().startsWith("postgres"),
  REDIS_QUEUE_URL: z.string().url().startsWith("redis"),
  STRIPE_SECRET_KEY: z.string().min(20).startsWith("sk_"),
  STRIPE_WEBHOOK_SECRET: z.string().min(20).startsWith("whsec_"),
  INTERNAL_SIGNING_SECRET: z.string().min(32),
});

function parseServerEnv() {
  const parsed = serverEnvSchema.safeParse(process.env);
  if (!parsed.success) {
    const invalidKeys = parsed.error.issues.map((i) => `${i.path.join(".")}: ${i.message}`);
    // Log ONLY key names and schema errors — NEVER print process.env values!
    console.error("FATAL: Invalid server environment configuration:\n" + invalidKeys.join("\n"));
    process.exit(1);
  }
  return Object.freeze(parsed.data);
}

export const serverEnv = parseServerEnv();
```

```typescript
// src/env/client.ts — Safe for browser bundles: explicit NEXT_PUBLIC_* mapping only
import { z } from "zod";

const clientEnvSchema = z.object({
  NEXT_PUBLIC_APP_URL: z.string().url(),
  NEXT_PUBLIC_SUPABASE_URL: z.string().url(),
  NEXT_PUBLIC_SUPABASE_ANON_KEY: z.string().min(20),
});

export const clientEnv = Object.freeze(
  clientEnvSchema.parse({
    NEXT_PUBLIC_APP_URL: process.env.NEXT_PUBLIC_APP_URL,
    NEXT_PUBLIC_SUPABASE_URL: process.env.NEXT_PUBLIC_SUPABASE_URL,
    NEXT_PUBLIC_SUPABASE_ANON_KEY: process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY,
  })
);
```

### 2. Keyless GitHub OIDC Cloud Federation & `--ignore-scripts` Frozen Lockfile Gate
Authenticate CI jobs via short-lived OIDC JWTs scoped to exact branch/environment `sub` claims, disable lifecycle scripts by default, and scan git diffs with `gitleaks` on every pull request.

```yaml
name: hardened-ci-deploy
on:
  push:
    branches: ["main"]

permissions:
  contents: read
  id-token: write # Required strictly for short-lived OIDC federation

jobs:
  verify-and-deploy:
    runs-on: ubuntu-latest
    environment: production
    steps:
      - uses: actions/checkout@11bd71901bbe5b1630ceea73d27597364c9af683 # v4.2.2

      - name: Scan commit history for leaked secrets
        uses: gitleaks/gitleaks-action@ff98106e4c7b2bc287b24eaf42907196329070c7 # v2.3.9
        env:
          GITHUB_TOKEN: ${{ secrets.GITHUB_TOKEN }}

      - name: Frozen install with lifecycle scripts disabled
        run: npm ci --ignore-scripts --audit-level=high

      - name: Assume short-lived AWS role via OIDC (zero static keys)
        uses: aws-actions/configure-aws-credentials@ececac1a45f3b08a01d2dd070d28d111c5fe6722 # v4.1.0
        with:
          role-to-assume: arn:aws:iam::123456789012:role/prod-github-oidc-deploy
          aws-region: us-east-1
```

## Hard Rules (NEVER)
1. **NEVER** commit `.env`, `.env.local`, `.env.production`, `.pem`, or service-account `.json` files to git; enforce `.env*` (`!.env.example`) in `.gitignore` and `chmod 600 .env*` on local workstations and servers.
2. **NEVER** log `process.env`, `os.environ`, full request `Authorization`/`Cookie` headers, or connection strings containing embedded passwords.
3. **NEVER** import a module referencing server secrets into client/shared UI components; guard server config files with `import "server-only"`.
4. **NEVER** store long-lived static AWS, GCP, Azure, or npm publish tokens in CI when OIDC Workload Identity Federation / Trusted Publishing is supported.
5. **NEVER** run `npm install`, `pnpm install` (without `--frozen-lockfile`), or unrestricted `postinstall` scripts in CI pipelines; use `npm ci --ignore-scripts`, `pnpm install --frozen-lockfile --ignore-scripts` (with explicit `pnpm.onlyBuiltDependencies`), or `uv sync --frozen`.
6. **NEVER** consider a leaked secret "fixed" by deleting it in a follow-up git commit; immediately revoke and rotate the credential at the provider.

## Verification Gate
- Boot the application with one required secret unset and confirm it exits immediately with code `1`, naming the missing key without printing any sibling environment values.
- Inspect built frontend assets (`.next/static` or `dist/assets`) with `grep -rnE 'whsec_|sk_live_|PRIVATE KEY|POSTGRES'` and confirm zero matches.
- Verify `git check-ignore .env .env.local .env.production` succeeds for all three paths and `stat -f '%Lp' .env` (macOS) / `stat -c '%a' .env` (Linux) equals `600`.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
