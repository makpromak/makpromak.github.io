---
name: "supabase-rls-auth-architect"
description: "Architect high-performance Supabase Row-Level Security (RLS) policies, hardened SECURITY DEFINER helpers, and SSR cookie authentication. Use when configuring Supabase tables, fixing slow RLS policies, or wiring Next.js SSR auth."
version: "1.0.0"
category: "05-backend-api-data"
tags: ["supabase", "rls", "postgresql", "authentication", "multi-tenant", "ssr", "nextjs"]
globs: ["**/supabase/**/*.sql", "**/migrations/**/*.sql", "**/lib/supabase/**/*.ts", "**/middleware.ts", "**/proxy.ts"]
---

# Supabase RLS Performance & SSR Auth Architecture

## When to Activate
- Creating or auditing Supabase `public` schema tables, multi-tenant authorization rules, or Storage bucket policies.
- Optimizing slow Supabase queries caused by per-row `auth.uid()` / `auth.jwt()` evaluation inside RLS policies.
- Authoring `SECURITY DEFINER` Postgres functions or workspace membership lookup helpers.
- Implementing Supabase Auth in Next.js App Router, Remix, SvelteKit, or server actions via `@supabase/ssr`.

## Why Default LLM Output Fails
- **100x slower uncached `auth.uid()` calls:** Writing `USING (user_id = auth.uid())` forces Postgres to invoke `auth.uid()` on **every single candidate row**. Wrapping it in `(select auth.uid())` allows the query planner to hoist the call into a single `initPlan` evaluated once per query.
- **Missing `WITH CHECK` on mutations:** LLMs frequently write `FOR UPDATE USING (tenant_id = ...)` without a matching `WITH CHECK (...)` clause, allowing an authenticated user to mutate `tenant_id` or `owner_id` on an owned row and transfer poisoned data into another tenant.
- **Search-path hijacking in `SECURITY DEFINER`:** Defining helper functions with `SECURITY DEFINER` without `SET search_path = ''` and explicit `public.` table qualification exposes superuser/owner privileges to object-shadowing attacks.
- **Server-side `getSession()` spoofing:** Calling `supabase.auth.getSession()` in server components, route handlers, or middleware trusts raw, unverified cookie JSON that a client can forge; only `supabase.auth.getUser()` cryptographically re-verifies the token with Supabase Auth.
- **Client-bundle `SERVICE_ROLE` leaks:** Importing `SUPABASE_SERVICE_ROLE_KEY` in shared utilities or prefixing it with `NEXT_PUBLIC_` grants every browser visitor unrestricted admin bypass over all RLS policies.

## Production Patterns

### 1. `initPlan`-Cached RLS Policies + Hardened `SECURITY DEFINER` Helpers
Enable RLS on every `public` table immediately at creation, index all policy predicate columns, wrap `(select auth.uid())` in scalar subqueries, and define explicit per-operation policies (`SELECT`, `INSERT`, `UPDATE`, `DELETE`) with strict `USING` + `WITH CHECK` symmetry.

```sql
CREATE TABLE public.projects (
    id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    workspace_id  uuid NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
    created_by    uuid NOT NULL REFERENCES auth.users(id),
    name          text NOT NULL CHECK (char_length(name) BETWEEN 1 AND 140),
    created_at    timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_projects_workspace_id ON public.projects (workspace_id);
CREATE INDEX idx_workspace_members_lookup ON public.workspace_members (user_id, workspace_id, role);

ALTER TABLE public.projects ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.projects FORCE ROW LEVEL SECURITY;

-- Hardened membership helper: empty search_path, schema-qualified tables, restricted EXECUTE
CREATE OR REPLACE FUNCTION public.is_workspace_member(target_workspace uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT EXISTS (
        SELECT 1
        FROM public.workspace_members AS wm
        WHERE wm.workspace_id = target_workspace
          AND wm.user_id = (SELECT auth.uid())
    );
$$;

REVOKE ALL ON FUNCTION public.is_workspace_member(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_workspace_member(uuid) TO authenticated;

CREATE POLICY "projects_select_members"
    ON public.projects FOR SELECT TO authenticated
    USING ((SELECT public.is_workspace_member(workspace_id)));

CREATE POLICY "projects_insert_members"
    ON public.projects FOR INSERT TO authenticated
    WITH CHECK (
        created_by = (SELECT auth.uid())
        AND (SELECT public.is_workspace_member(workspace_id))
    );

CREATE POLICY "projects_update_members"
    ON public.projects FOR UPDATE TO authenticated
    USING ((SELECT public.is_workspace_member(workspace_id)))
    WITH CHECK ((SELECT public.is_workspace_member(workspace_id)));

CREATE POLICY "projects_delete_admins"
    ON public.projects FOR DELETE TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.workspace_members AS wm
            WHERE wm.workspace_id = projects.workspace_id
              AND wm.user_id = (SELECT auth.uid())
              AND wm.role IN ('owner', 'admin')
        )
    );
```

### 2. Server-Verified SSR Auth (`getUser()`) & Server-Only Admin Isolation
Separate cookie-backed user clients from privileged service-role clients enforced by `import "server-only"`.

```typescript
import "server-only";
import { cookies } from "next/headers";
import { createServerClient } from "@supabase/ssr";
import { createClient } from "@supabase/supabase-js";

export async function createAuthenticatedServerClient() {
  const cookieStore = await cookies();
  const supabase = createServerClient(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!,
    {
      cookies: {
        getAll: () => cookieStore.getAll(),
        setAll: (cookiesToSet) => {
          try {
            cookiesToSet.forEach(({ name, value, options }) =>
              cookieStore.set(name, value, options)
            );
          } catch {
            // Server Component render context; middleware refreshes session cookies
          }
        },
      },
    }
  );

  // CRITICAL: Always verify via getUser(), NEVER getSession() on the server
  const { data: { user }, error } = await supabase.auth.getUser();
  if (error || !user) {
    throw new Response("Unauthorized", { status: 401 });
  }
  return { supabase, user };
}

export function createServiceRoleAdminClient() {
  const serviceKey = process.env.SUPABASE_SERVICE_ROLE_KEY;
  if (!serviceKey) throw new Error("Missing SUPABASE_SERVICE_ROLE_KEY");
  return createClient(process.env.NEXT_PUBLIC_SUPABASE_URL!, serviceKey, {
    auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
  });
}
```

## Hard Rules (NEVER)
1. **NEVER** create a table in an exposed schema (`public`) without enabling RLS (`ENABLE ROW LEVEL SECURITY`) in the same migration.
2. **NEVER** write bare `auth.uid()` or `auth.jwt()` directly in RLS expressions; always wrap as `(SELECT auth.uid())` so Postgres caches the `initPlan`.
3. **NEVER** write `FOR UPDATE` or `FOR ALL` RLS policies without an explicit `WITH CHECK (...)` clause.
4. **NEVER** write a `SECURITY DEFINER` function without `SET search_path = ''`, fully qualified `schema.table` names, and `REVOKE ALL ... FROM PUBLIC, anon`.
5. **NEVER** use `supabase.auth.getSession()` for server-side authorization decisions; always call `supabase.auth.getUser()`.
6. **NEVER** expose `SUPABASE_SERVICE_ROLE_KEY` to client code or `NEXT_PUBLIC_*` environment variables.

## Verification Gate
- Query `pg_tables` to ensure zero exposed tables lack RLS:
  ```sql
  SELECT tablename FROM pg_tables WHERE schemaname = 'public' AND NOT rowsecurity;
  ```
- Run `EXPLAIN (ANALYZE, BUFFERS)` under `SET LOCAL ROLE authenticated; SET LOCAL "request.jwt.claim.sub" = '<uuid>';` and verify `InitPlan 1 (returns $0)` appears once at the top of the plan instead of a per-row function filter.
- Grep the codebase for `getSession(` inside server routes/actions and `SUPABASE_SERVICE_ROLE_KEY` outside `server-only` modules; both counts must be zero.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
