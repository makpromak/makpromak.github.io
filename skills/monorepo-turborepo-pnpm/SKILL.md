---
name: "monorepo-turborepo-pnpm"
description: "Use when architecting or scaling TypeScript monorepos with pnpm workspaces and Turborepo. Enforces strict package.json exports boundaries, JIT vs compiled package patterns, env-safe turbo.json cache hashing, affected-only CI, and Changesets."
version: "1.0.0"
category: "10-architecture-dx-oss"
tags: ["monorepo", "turborepo", "pnpm", "workspaces", "typescript", "changesets"]
globs: ["**/pnpm-workspace.yaml", "**/turbo.json", "**/package.json"]
---

# Scalable TypeScript Monorepos with `pnpm` & Turborepo

## When to Activate
Activate this skill when designing, migrating, or debugging multi-package TypeScript monorepos (`apps/*`, `packages/*`, `tooling/*`) using `pnpm` workspaces and Turborepo v2+, fixing poisoned remote cache hits, eliminating cross-package relative import leaks, or automating package releases with Changesets.

## Why Default LLM Output Fails
1. **Cross-package relative imports bypass encapsulation:** Writing `import { Button } from '../../../packages/ui/src/Button'` compiles every file twice across app boundaries, breaks bundler tree-shaking, and bypasses package public APIs.
2. **Legacy Turborepo v1 `"pipeline"` & missing `env` keys:** Emitting deprecated `"pipeline"` instead of Turborepo v2 `"tasks"`, or omitting `NEXT_PUBLIC_*` / `API_BASE_URL` from `turbo.json` `"env"`, causes staging build artifacts to replay from cache during production deploys!
3. **Version skew across workspace packages:** Specifying `"typescript": "^5.4.0"` in one package and `"^5.7.2"` in another creates duplicate `node_modules` graphs instead of pinning shared versions once in `pnpm-workspace.yaml` `catalog:`.
4. **Rebuilding unaffected apps on every PR:** Running `pnpm -r test build` unconditionally wastes 12 minutes in CI on a 1-line docs edit when `--filter="...[origin/main]"` isolates affected graph dependents.

## Production Patterns

### 1. Centralized `pnpm-workspace.yaml` Catalog & Strict `package.json` `"exports"`
Centralize shared toolchain versions via `pnpm` catalogs, reference internal packages via `"workspace:*"`, and expose strictly curated entrypoints through `package.json` `"exports"` (using JIT `.ts` exports for internal-only apps, or dual `types` + `import` dist outputs for published npm packages).

```yaml
# pnpm-workspace.yaml
packages:
  - "apps/*"
  - "packages/*"
  - "tooling/*"

catalog:
  typescript: "5.7.3"
  vitest: "3.0.5"
  zod: "3.24.2"
```

```json
{
  "name": "@acme/domain",
  "version": "1.2.0",
  "private": true,
  "type": "module",
  "exports": {
    ".": {
      "types": "./src/index.ts",
      "default": "./src/index.ts"
    },
    "./billing": {
      "types": "./src/billing/index.ts",
      "default": "./src/billing/index.ts"
    }
  },
  "dependencies": {
    "@acme/tsconfig": "workspace:*",
    "zod": "catalog:"
  },
  "devDependencies": {
    "typescript": "catalog:",
    "vitest": "catalog:"
  }
}
```

### 2. Deterministic Turborepo v2 `turbo.json` Cache Graph & Affected-Only CI
Use `"tasks"` (Turborepo v2+), exclude Next.js internal build cache (`!.next/cache/**`) from uploaded outputs, explicitly hash every inlined build-time environment variable under `"env"`, and scope CI runs to the Git diff graph.

```json
{
  "$schema": "https://turbo.build/schema.json",
  "ui": "tui",
  "globalDependencies": [".env", "tsconfig.base.json"],
  "globalEnv": ["NODE_ENV", "CI"],
  "tasks": {
    "build": {
      "dependsOn": ["^build"],
      "inputs": ["$TURBO_DEFAULT$", ".env.production*"],
      "env": ["NEXT_PUBLIC_APP_URL", "NEXT_PUBLIC_POSTHOG_KEY"],
      "passThroughEnv": ["STRIPE_SECRET_KEY", "DATABASE_URL"],
      "outputs": ["dist/**", ".next/**", "!.next/cache/**"]
    },
    "typecheck": {
      "dependsOn": ["^build"],
      "outputs": []
    },
    "lint": {
      "dependsOn": ["^build"],
      "outputs": []
    },
    "test": {
      "dependsOn": ["^build"],
      "inputs": ["$TURBO_DEFAULT$", "vitest.config.*"],
      "outputs": ["coverage/**"]
    },
    "dev": {
      "cache": false,
      "persistent": true
    }
  }
}
```

```bash
# CI: execute lint, typecheck, and test ONLY on packages affected since origin/main
pnpm install --frozen-lockfile
pnpm turbo run lint typecheck test --filter="...[origin/main]"
```

## Hard Rules (NEVER)
- **NEVER** import across workspace packages via relative filesystem paths (`../../packages/*`); always import via the workspace package name (`@acme/domain/billing`) governed by `"exports"`.
- **NEVER** inline a build-time environment variable (`process.env.NEXT_PUBLIC_*`, `import.meta.env.VITE_*`) without listing it in `turbo.json` `"env"` or `"globalEnv"`, or remote caches will serve staging URLs to production.
- **NEVER** list runtime-only secrets (`DATABASE_URL`, `STRIPE_SECRET_KEY`) inside `"env"` where they bust build caches unnecessarily — place runtime-only secrets in `"passThroughEnv"` (and never access them at static build time unless required).
- **NEVER** cache `"dev"` or watch tasks (`"cache": false, "persistent": true` is mandatory) or include `.next/cache/**` inside Turborepo `"outputs"`.
- **NEVER** publish workspace packages manually with raw `npm publish` when `"workspace:*"` specifiers exist; run `pnpm publish -r` or `changeset publish` so `pnpm` rewrites `"workspace:*"` to exact semver ranges.

## Verification Gate
1. Run `pnpm install --frozen-lockfile` and `pnpm list -r --depth -1` to verify clean workspace linking with zero phantom peer warnings.
2. Execute `pnpm turbo run build typecheck --summarize` twice in a row and confirm the second run hits `FULL TURBO` (`100% cached`) in `< 500ms`.
3. Grep `apps/` and `packages/` for `\.\./\.\./packages/` or `\.\./\.\./apps/` and verify `0` cross-boundary relative imports exist.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
