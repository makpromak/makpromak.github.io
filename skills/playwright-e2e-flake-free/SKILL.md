---
name: "playwright-e2e-flake-free"
description: "Write zero-flake Playwright E2E tests using accessible role/label locators, web-first auto-retrying assertions, shared storageState auth projects, per-worker data isolation, and CI trace artifacts."
version: "1.0.0"
category: "07-testing-qa-debugging"
tags: ["playwright", "e2e-testing", "flaky-tests", "qa-automation", "typescript", "ci-cd"]
globs: ["playwright.config.ts", "playwright.config.mjs", "e2e/**/*.ts", "tests/**/*.spec.ts"]
---

# Flake-Free Playwright E2E Engineering

## When to Activate
- Writing, refactoring, or triaging Playwright end-to-end or component integration suites (`*.spec.ts`, `playwright.config.ts`).
- Eliminating intermittent CI failures caused by hydration races, animation delays, shared database state, or brittle DOM selectors.
- Designing fast multi-worker authentication flows, seeded tenant fixtures, or deterministic clock and network assertions.

## Why Default LLM Output Fails
- **Brittle implementation selectors:** Default generated tests target `.btn-primary`, `div.card > span:nth-child(2)`, or Tailwind utility classes that shatter on harmless styling refactors while ignoring broken accessibility trees.
- **Non-retrying snapshot assertions:** Writing `expect(await page.isVisible('...')).toBe(true)` or `const text = await loc.textContent(); expect(text).toBe(...)` evaluates a single instant before React hydration or async mutations settle.
- **Arbitrary sleep band-aids:** Dropping `await page.waitForTimeout(2000)` slows suites by minutes locally and still flakes on loaded 2-vCPU CI runners.
- **Repeated UI logins and shared seed rows:** Logging in via the `/login` form inside `beforeEach` wastes 70% of suite runtime, while parallel workers mutating the same `admin@example.com` tenant trigger random race failures.

## Production Patterns

### 1. Shared `storageState` Auth Setup + CI Trace Configuration
Authenticate once in a dedicated setup project, persist cookies/storage to an untracked file, and capture full DOM/network traces automatically on the first CI retry.

```ts
// playwright.config.ts
import { defineConfig, devices } from '@playwright/test';

export default defineConfig({
  testDir: './e2e',
  fullyParallel: true,
  forbidOnly: Boolean(process.env.CI),
  retries: process.env.CI ? 2 : 0,
  workers: process.env.CI ? 4 : undefined,
  reporter: process.env.CI ? [['github'], ['html', { open: 'never' }]] : 'list',
  use: {
    baseURL: process.env.PLAYWRIGHT_BASE_URL ?? 'http://127.0.0.1:3000',
    trace: 'on-first-retry',
    screenshot: 'only-on-failure',
    video: 'retain-on-failure',
    actionTimeout: 10_000,
  },
  projects: [
    {
      name: 'setup',
      testMatch: /.*\.setup\.ts/,
    },
    {
      name: 'chromium',
      use: {
        ...devices['Desktop Chrome'],
        storageState: 'playwright/.auth/member.json',
      },
      dependencies: ['setup'],
    },
  ],
});
```

```ts
// e2e/auth.setup.ts
import { test as setup, expect } from '@playwright/test';

const authFile = 'playwright/.auth/member.json';

setup('authenticate standard workspace member', async ({ page }) => {
  await page.goto('/login');
  await page.getByLabel('Work email').fill(process.env.E2E_USER_EMAIL!);
  await page.getByLabel('Password').fill(process.env.E2E_USER_PASSWORD!);
  await page.getByRole('button', { name: 'Sign in' }).click();

  await expect(page).toHaveURL(/\/dashboard$/);
  await expect(page.getByRole('heading', { name: 'Workspace Overview' })).toBeVisible();
  await page.context().storageState({ path: authFile });
});
```

### 2. Per-Test Isolated Fixtures, Semantic Locators & Web-First Assertions
Provision isolated records per test via the fast API `request` context, drive the UI strictly through accessible roles/labels, synchronize on explicit responses or web-first `expect(locator)` matchers, and clean up automatically.

```ts
// e2e/fixtures.ts
import crypto from 'node:crypto';
import { test as base, expect } from '@playwright/test';

type ProjectFixture = {
  isolatedProject: { id: string; name: string };
};

export const test = base.extend<ProjectFixture>({
  isolatedProject: async ({ request }, use, testInfo) => {
    const suffix = `${testInfo.parallelIndex}-${crypto.randomUUID().slice(0, 8)}`;
    const createRes = await request.post('/api/projects', {
      data: { name: `Billing Migration ${suffix}` },
    });
    expect(createRes.ok()).toBeTruthy();
    const project = (await createRes.json()) as { id: string; name: string };

    await use(project);

    await request.delete(`/api/projects/${project.id}`);
  },
});

export { expect };
```

```ts
// e2e/project-rename.spec.ts
import { test, expect } from './fixtures';

test('renames an isolated project and persists across reload', async ({ page, isolatedProject }) => {
  await page.goto(`/projects/${isolatedProject.id}/settings`);

  const nameInput = page.getByLabel('Project name');
  await expect(nameInput).toHaveValue(isolatedProject.name);

  const updatedName = `${isolatedProject.name} Updated`;
  await nameInput.fill(updatedName);

  const saveResponse = page.waitForResponse(
    (res) => res.url().includes(`/api/projects/${isolatedProject.id}`) && res.request().method() === 'PATCH',
  );
  await page.getByRole('button', { name: 'Save changes' }).click();
  expect((await saveResponse).status()).toBe(200);

  await expect(page.getByRole('status')).toHaveText(/Project settings saved/i);
  await page.reload();
  await expect(page.getByRole('heading', { level: 1, name: updatedName })).toBeVisible();
});
```

### 3. Locator Priority Ladder
1. `page.getByRole(role, { name })` — buttons, links, headings, dialogs, tabs, checkboxes, rows.
2. `page.getByLabel(text)` — all form inputs, selects, and textareas (simultaneously verifies accessible form labeling).
3. `page.getByText(text)` — non-interactive copy, badges, and status messages.
4. `page.getByTestId(id)` — last-resort escape hatch exclusively for canvas charts, third-party iframes, or dynamic coordinates without semantic roles.

## Hard Rules (NEVER)
- **NEVER call `page.waitForTimeout(ms)` or `setTimeout` in any test or page object.** Synchronize on `await expect(locator).toBeVisible()`, `toHaveText()`, `expect.poll()`, or `page.waitForResponse()`.
- **NEVER assert on one-shot synchronous evaluations** such as `expect(await locator.isVisible()).toBe(true)` or `expect(await locator.count()).toBe(3)`—always use `await expect(locator).toBeVisible()` and `await expect(locator).toHaveCount(3)`.
- **NEVER couple locators to CSS utility classes, DOM nesting depth, or auto-generated hashes** (e.g., `.flex > div:nth-child(3)`, `[class*="styles_button"]`).
- **NEVER share mutable database records across parallel test files.** Every mutating spec must create uniquely namespaced data (`parallelIndex` + UUID) or run inside an isolated tenant.
- **NEVER mock your own first-party backend routes in full E2E specs** unless explicitly testing rare chaos faults (`503`, network abort); mock only external third-party SaaS upstreams.
- **NEVER commit `playwright/.auth/*.json` session files to Git.** Add `playwright/.auth/` to `.gitignore`.

## Verification Gate
1. Scan `e2e/` and `tests/` to confirm zero occurrences of `waitForTimeout`, `networkidle` (on streaming/SSE pages), `.nth-child`, or `expect(await `.
2. Run the new or modified spec across parallel workers with `--repeat-each=5 --workers=4` to expose ordering dependencies and race conditions before opening a PR.
3. Confirm `forbidOnly: Boolean(process.env.CI)` is active so stray `test.only` calls fail CI immediately.
4. Verify failure diagnostics by confirming `trace: 'on-first-retry'` produces an inspectable `trace.zip` artifact in CI workflow uploads.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
