---
name: "nextjs-15-app-router"
description: "Architect zero-waterfall Next.js 15 and React 19 App Router apps with awaited async request APIs, parallel Suspense streaming, Zod-typed Server Actions, surgical cache tags, and strict client-leaf isolation."
version: "1.0.0"
category: "03-frontend-react-nextjs"
tags: ["nextjs-15", "app-router", "react-19", "server-components", "server-actions", "caching", "suspense"]
globs: ["app/**/*.tsx", "app/**/*.ts", "src/app/**/*.tsx", "src/app/**/*.ts", "next.config.*"]
---

# Next.js 15 App Router Architecture

## When to Activate
- Building or refactoring routes, layouts, Route Handlers, or Server Actions in Next.js 15+ with React 19.
- Fixing Next.js 15 migration breakages around synchronous `params`, `searchParams`, `cookies()`, or `headers()`.
- Eliminating slow Time-to-First-Byte (TTFB) caused by sequential `await` server waterfalls or oversized `'use client'` trees.
- Designing mutation flows with Zod validation, `useActionState`, and tag-based cache invalidation (`revalidateTag`).

## Why Default LLM Output Fails
- **Outdated Next.js 13/14 sync signatures:** Models routinely write `({ params }: { params: { slug: string } })` or `cookies().get('sid')` synchronously. In Next.js 15, `params`, `searchParams`, `cookies()`, `headers()`, and `draftMode()` are asynchronous Promises and fail runtime/type checks unless awaited.
- **Sequential server waterfalls:** Models chain `const user = await getUser(); const org = await getOrg(); const metrics = await getMetrics();` at the top of a page, summing network latencies and blocking the entire HTML shell on the slowest query.
- **Root-level `'use client'` pollution:** Adding `'use client'` at the top of a page just to support one toggle button drags data helpers, formatters, and markdown parsers into the client JavaScript bundle.
- **Unauthenticated throwing Server Actions:** Server Actions compile to public `POST` endpoints. Trusting client arguments without session verification and Zod `.safeParse()`, or nuking global caches with `revalidatePath('/', 'layout')`, introduces security holes and latency spikes.

## Production Patterns

### 1. Awaited Request APIs + Parallel Preload + Suspense Streaming
Start independent queries concurrently and isolate non-critical slow panels behind `<Suspense>` so the primary shell streams in `<100ms`.

```tsx
// app/(dashboard)/projects/[projectId]/page.tsx
import { Suspense } from 'react';
import { cookies } from 'next/headers';
import { notFound } from 'next/navigation';
import { getProjectSummary, getProjectViewer, getSlowUsageAnalytics } from '@/server/queries/projects';
import { InteractiveFilterShell } from './interactive-filter-shell';

interface ProjectPageProps {
  params: Promise<{ projectId: string }>;
  searchParams: Promise<{ range?: string }>;
}

export default async function ProjectPage({ params, searchParams }: ProjectPageProps) {
  // Next.js 15: params, searchParams, cookies(), and headers() MUST be awaited
  const [{ projectId }, resolvedSearch, cookieStore] = await Promise.all([
    params,
    searchParams,
    cookies(),
  ]);

  const range = resolvedSearch.range === '30d' ? '30d' : '7d';
  const locale = cookieStore.get('NEXT_LOCALE')?.value ?? 'en';

  // Fire independent critical reads concurrently — zero sequential waterfall
  const [viewer, project] = await Promise.all([
    getProjectViewer(),
    getProjectSummary(projectId),
  ]);

  if (!project || !viewer.canRead(project.orgId)) {
    notFound();
  }

  return (
    <main className="mx-auto max-w-6xl space-y-6 p-6">
      <header className="flex items-center justify-between">
        <h1 className="text-2xl font-semibold tracking-tight">{project.name}</h1>
        <span className="font-mono text-xs uppercase text-zinc-500">{locale}</span>
      </header>

      {/* Client wrapper stays a thin leaf; Server Component passes as children */}
      <InteractiveFilterShell activeRange={range}>
        <Suspense key={range} fallback={<AnalyticsSkeleton />}>
          <UsageAnalyticsPanel projectId={project.id} range={range} />
        </Suspense>
      </InteractiveFilterShell>
    </main>
  );
}

async function UsageAnalyticsPanel({ projectId, range }: { projectId: string; range: '7d' | '30d' }) {
  const series = await getSlowUsageAnalytics(projectId, range);
  return <pre className="rounded-md border p-4 font-mono text-xs">{JSON.stringify(series)}</pre>;
}

function AnalyticsSkeleton() {
  return <div className="h-48 animate-pulse rounded-md bg-zinc-900/10 dark:bg-zinc-100/10" />;
}
```

### 2. Guarded Server Queries + Zod-Validated Server Actions with `revalidateTag`
Protect server modules with `import 'server-only'`, tag cached reads deterministically, and return structured state from Server Actions for React 19 `useActionState`.

```ts
// src/server/actions/rename-project.ts
'use server';

import 'server-only';
import { z } from 'zod';
import { revalidateTag } from 'next/cache';
import { requireSessionUser } from '@/server/auth/session';
import { db } from '@/server/db';

const RenameProjectSchema = z.object({
  projectId: z.string().uuid(),
  name: z.string().trim().min(3, 'Name must be at least 3 characters').max(64),
});

export type RenameActionState =
  | { status: 'idle' }
  | { status: 'error'; message: string; fieldErrors?: Record<string, string[]> }
  | { status: 'success'; updatedName: string };

export async function renameProjectAction(
  _prevState: RenameActionState,
  formData: FormData,
): Promise<RenameActionState> {
  // 1. Always verify session & tenant authorization inside the action itself
  const user = await requireSessionUser();

  // 2. Validate untrusted FormData with Zod safeParse (never throw for user input)
  const parsed = RenameProjectSchema.safeParse({
    projectId: formData.get('projectId'),
    name: formData.get('name'),
  });

  if (!parsed.success) {
    return {
      status: 'error',
      message: 'Check the highlighted fields.',
      fieldErrors: parsed.error.flatten().fieldErrors,
    };
  }

  const { projectId, name } = parsed.data;
  const updated = await db.project.updateMany({
    where: { id: projectId, members: { some: { userId: user.id, role: { in: ['OWNER', 'ADMIN'] } } } },
    data: { name },
  });

  if (updated.count === 0) {
    return { status: 'error', message: 'Project not found or insufficient permissions.' };
  }

  // 3. Bust only the affected cache tag instead of revalidating the entire site
  revalidateTag(`project:${projectId}`);
  revalidateTag(`org-projects:${user.activeOrgId}`);

  return { status: 'success', updatedName: name };
}
```

## Hard Rules (NEVER)
1. **NEVER access `params`, `searchParams`, `cookies()`, or `headers()` synchronously** in Next.js 15; always type route props as `Promise<...>` and `await` them (or unwrap with `use()` in Client Components).
2. **NEVER execute independent `await` queries sequentially** in a Server Component when they do not depend on each other's output; group them with `Promise.all` or split slow widgets into `<Suspense>` children.
3. **NEVER place `'use client'` on route `page.tsx` or `layout.tsx` files**; extract interactive state into minimal leaf components and pass Server Components through `children` or named ReactNode slots.
4. **NEVER trust middleware alone to protect Server Actions**; every `'use server'` function is a directly addressable HTTP endpoint and must enforce authentication, tenant ownership, and Zod input parsing internally.
5. **NEVER import database clients or secret environment readers without `import 'server-only'`** at the top of the module to guarantee build-time failure if accidentally imported by a client leaf.
6. **NEVER assume `fetch()` or `GET` Route Handlers cache implicitly** in Next.js 15; opt into caching explicitly with `next: { revalidate, tags }` or `'use cache'` where staleness is acceptable.

## Verification Gate
1. Run `pnpm tsc --noEmit` and confirm zero unawaited `Promise` errors on `PageProps` and `LayoutProps` across `app/**`.
2. Scan client boundaries with `rg -l "^['\"]use client['\"]" app src` and verify zero `page.tsx` or `layout.tsx` files appear in the output.
3. Inspect server modules with `rg -L "server-only" src/server/` to ensure every DB, auth, and secret module fails closed on client import.
4. Run `pnpm next build` and inspect the First Load JS table; verify marketing and dashboard shell routes stay lean without leaking server ORM or validation libraries into client chunks.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
