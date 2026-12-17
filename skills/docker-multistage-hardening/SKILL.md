---
name: "docker-multistage-hardening"
description: "Author hardened multi-stage Dockerfiles with BuildKit dependency cache mounts, slim or distroless runtime images under 80MB, non-root UID 10001 execution, tini + exec-form SIGTERM handling, and strict .dockerignore."
version: "1.0.0"
category: "08-devops-cloud-containers"
tags: ["docker", "containers", "devsecops", "buildkit", "distroless", "kubernetes"]
globs: ["**/Dockerfile", "**/Dockerfile.*", "**/.dockerignore", "**/docker-compose*.yml"]
---

# Hardened Multi-Stage Dockerfiles

## When to Activate
- Creating, optimizing, or security-auditing `Dockerfile`, `.dockerignore`, or container build pipelines for Node.js, TypeScript, Python, or Go services.
- Shrinking bloated `900MB+` images down to `<80MB` slim or distroless runtime stages with sub-10-second cached rebuilds.
- Fixing broken `SIGTERM` graceful shutdowns (`10s–30s` connection drops during rolling deploys) or root-user container vulnerabilities.

## Why Default LLM Output Fails
- **Single-stage fat images:** Shipping `FROM node:22` with compilers, `git`, `curl`, devDependencies, TypeScript sources, and `1.1GB` attack surface straight into production.
- **Broken layer cache ordering:** Running `COPY . .` before `npm ci` / `pnpm install`, invalidating the entire dependency download cache on every single one-line code edit, and ignoring BuildKit `--mount=type=cache`.
- **Root UID 0 execution:** Omitting an explicit `USER 10001:10001`, allowing any application RCE or path-traversal bug full root privileges inside the container namespace.
- **Shell-form `PID 1` signal swallowing:** Writing `CMD npm start` or `CMD node dist/server.js` runs `/bin/sh -c` (and `npm`) as `PID 1`, which ignores `SIGTERM` from Kubernetes/Docker, stalls until `terminationGracePeriodSeconds` expires, and violently `SIGKILL`s active HTTP requests.
- **Leaked secrets in build context:** Missing `.dockerignore` (copying `.env`, `.git`, local `node_modules`) or baking tokens into `ARG` / `ENV` layers visible via `docker history`.

## Production Patterns

### 1. Strict `.dockerignore` Allowlist Hygiene
Block secrets, VCS history, test artifacts, and host binaries from ever entering the Docker build daemon context.

```gitignore
# .dockerignore
**/.git
**/.github
**/.env
**/.env.*
**/node_modules
**/.pnpm-store
**/dist
**/coverage
**/playwright-report
**/test-results
**/*.heapsnapshot
**/*.cpuprofile
**/*.md
Dockerfile*
docker-compose*.yml
```

### 2. BuildKit Multi-Stage Node.js / TypeScript Dockerfile (`<80MB`, Non-Root, `tini` PID 1)
Pin major/digest base tags, cache package stores via BuildKit `--mount=type=cache`, prune devDependencies before the final stage, install `tini` as `PID 1` zombie reaper + signal forwarder, run as UID `10001`, and verify liveness with a zero-curl native `HEALTHCHECK`.

```dockerfile
# syntax=docker/dockerfile:1.7

# Stage 1: Fetch & compile with cached pnpm store
FROM node:22.14-bookworm-slim AS build
ENV PNPM_HOME="/pnpm"
ENV PATH="$PNPM_HOME:$PATH"
RUN corepack enable && corepack prepare pnpm@9.15.4 --activate
WORKDIR /app

# Copy lockfiles ONLY first so source edits preserve cached dependency layers
COPY package.json pnpm-lock.yaml ./
RUN --mount=type=cache,id=pnpm-store,target=/pnpm/store \
    pnpm install --frozen-lockfile

COPY tsconfig.json ./
COPY src ./src
RUN pnpm run build && pnpm prune --prod

# Stage 2: Minimal hardened production runtime
FROM node:22.14-bookworm-slim AS runtime
RUN apt-get update \
    && apt-get install -y --no-install-recommends tini ca-certificates \
    && rm -rf /var/lib/apt/lists/* \
    && groupadd --gid 10001 appgroup \
    && useradd --uid 10001 --gid appgroup --shell /usr/sbin/nologin --no-create-home appuser

ENV NODE_ENV=production \
    PORT=3000
WORKDIR /app

# Copy read-only owned artifacts; non-root user cannot mutate application code at runtime
COPY --from=build --chown=root:root /app/node_modules ./node_modules
COPY --from=build --chown=root:root /app/dist ./dist
COPY --from=build --chown=root:root /app/package.json ./package.json

USER 10001:10001
EXPOSE 3000

HEALTHCHECK --interval=15s --timeout=3s --start-period=10s --retries=3 \
  CMD ["node", "-e", "fetch('http://127.0.0.1:3000/healthz').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))"]

# Exec-form tini forwards SIGTERM directly to node for zero-drop connection draining
ENTRYPOINT ["/usr/bin/tini", "--", "node", "dist/server.js"]
```

### 3. Graceful `SIGTERM` Drain Handler in Application Entry
`tini` + exec-form `ENTRYPOINT` delivers `SIGTERM` cleanly, and the HTTP server stops accepting new sockets while draining in-flight requests within a bounded deadline:

```ts
// src/lifecycle.ts
import type { Server } from 'node:http';

export function registerGracefulShutdown(server: Server, closeResources: () => Promise<void>) {
  let shuttingDown = false;
  const shutdown = (signal: string) => {
    if (shuttingDown) return;
    shuttingDown = true;
    console.info(JSON.stringify({ level: 'info', msg: 'shutdown_initiated', signal }));

    const hardTimer = setTimeout(() => process.exit(1), 15_000);
    hardTimer.unref();

    server.close(async () => {
      await closeResources();
      process.exit(0);
    });
  };

  process.on('SIGTERM', () => shutdown('SIGTERM'));
  process.on('SIGINT', () => shutdown('SIGINT'));
}
```

### Distroless Alternative (Zero Shell in Production)
When zero OS packages or `HEALTHCHECK` shell helpers are required (e.g., Kubernetes `httpGet` probes handle health checks externally), copy compiled output into `gcr.io/distroless/nodejs22-debian12:nonroot` (`USER nonroot`, `ENTRYPOINT ["dist/server.js"]`) to eliminate `/bin/sh` entirely.

## Hard Rules (NEVER)
- **NEVER use shell-form `CMD` or `ENTRYPOINT`** (`CMD npm run start`, `CMD node server.js`) or wrap production processes in `npm` / `pnpm` / `yarn` inside the runtime container. Always invoke the binary directly in JSON array exec-form behind `tini` or `--init`.
- **NEVER run the final container stage as `root` (`UID 0`)** or grant `chown 10001` write ownership over executable code directories (`/app/dist`) unless explicitly required; give write access only to dedicated temp/data mounts (`/tmp`).
- **NEVER use floating `latest` base image tags** (`FROM node:latest`, `FROM python:latest`). Pin exact minor/patch tags or immutable `@sha256:...` digests.
- **NEVER pass private registry tokens, SSH keys, or API secrets via `ARG` or `ENV` during `docker build`.** Mount build-time secrets ephemerally via `RUN --mount=type=secret,id=npmrc,target=/root/.npmrc` so zero secret bytes persist in layer history.
- **NEVER ship a `Dockerfile` without a sibling `.dockerignore`** excluding `.env*`, `.git`, and host `node_modules` / `.venv`.

## Verification Gate
1. Build the image and verify `docker inspect <img_id> --format '{{.Config.User}}'` outputs `10001:10001` (or `nonroot`), never empty/root.
2. Check final image size (`docker image ls <img_name>`) and layer history (`docker history --no-trunc <img_name>`) to confirm zero leaked secrets and compact runtime layers (`<80MB` compressed / `<220MB` unpacked slim).
3. Test real signal delivery: run the container, issue `time docker stop <container>`, and verify it exits cleanly with code `0` in `<1s` rather than hanging `10s` until `SIGKILL` (`exit 137`).

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
