---
name: "react-19-composition-perf"
description: "Refactor React 19 components for scale and zero wasted renders using compound context slots, native ref props without forwardRef, useActionState, useOptimistic, direct imports without barrel files, and effect-free derived state."
version: "1.0.0"
category: "03-frontend-react-nextjs"
tags: ["react-19", "composition", "performance", "compound-components", "useoptimistic", "bundle-size"]
globs: ["**/*.tsx", "src/components/**/*.ts", "src/hooks/**/*.ts"]
---

# React 19 Composition & Rendering Performance

## When to Activate
- Designing reusable UI primitives, design-system components, forms, or high-frequency interactive views in React 19.
- Refactoring monolithic components bloated with 10+ boolean configuration props (`showHeader`, `isCompact`, `hasBadge`, `hideCancel`).
- Eliminating sluggish interactions caused by derived-state `useEffect` loops, unstable context values, or `index.ts` barrel re-exports.
- Implementing optimistic mutations and pending states with React 19 `useActionState`, `useOptimistic`, `useFormStatus`, and `use()`.

## Why Default LLM Output Fails
- **Legacy React 17/18 ceremonial wrappers:** LLMs still wrap every input in `React.forwardRef` and `<MyContext.Provider value={...}>`, ignoring React 19 native `ref` props and direct `<MyContext value={...}>` rendering.
- **Boolean-prop proliferation:** Instead of composable subcomponents, models keep adding flags (`withIcon`, `rightAction`, `isInline`, `footerText`), creating exponential branching inside one 400-line component.
- **Derived-state `useEffect` anti-patterns:** Models write `useEffect(() => setFiltered(items.filter(...)), [items, query])`, forcing an extra commit pass with stale intermediate state on every keystroke.
- **Barrel-file (`index.ts`) bundle tax:** Exporting 80 components and icons from `src/components/index.ts` forces bundlers and Vitest workers to parse the entire module graph for a single button import.

## Production Patterns

### 1. Compound Components + React 19 Native `ref` & `<Context value>`
Replace boolean prop soup with explicit compound slots sharing a narrow, domain-scoped context, passing `ref` as a standard prop.

```tsx
// src/components/ui/confirm-drawer.tsx
'use client';

import { createContext, use, useId, useState, type ComponentPropsWithRef, type ReactNode } from 'react';

interface DrawerContextValue {
  open: boolean;
  setOpen: (next: boolean) => void;
  titleId: string;
}

const DrawerContext = createContext<DrawerContextValue | null>(null);

function useDrawerContext() {
  // React 19: use() reads context cleanly (and can even be called after early returns)
  const ctx = use(DrawerContext);
  if (!ctx) throw new Error('ConfirmDrawer compound parts must render inside <ConfirmDrawer.Root>');
  return ctx;
}

function Root({ children, defaultOpen = false }: { children: ReactNode; defaultOpen?: boolean }) {
  const [open, setOpen] = useState(defaultOpen);
  const titleId = useId();

  // React 19: render <Context value={...}> directly without .Provider
  return <DrawerContext value={{ open, setOpen, titleId }}>{children}</DrawerContext>;
}

// React 19: ref is a regular prop on function components — no forwardRef needed
function Trigger({ ref, children, ...props }: ComponentPropsWithRef<'button'>) {
  const { setOpen } = useDrawerContext();
  return (
    <button ref={ref} type="button" onClick={() => setOpen(true)} {...props}>
      {children}
    </button>
  );
}

function Panel({ ref, children, ...props }: ComponentPropsWithRef<'section'>) {
  const { open, titleId } = useDrawerContext();
  if (!open) return null;
  return (
    <section ref={ref} role="dialog" aria-modal="true" aria-labelledby={titleId} {...props}>
      {children}
    </section>
  );
}

function Title({ children }: { children: ReactNode }) {
  const { titleId } = useDrawerContext();
  return <h2 id={titleId} className="text-lg font-semibold">{children}</h2>;
}

function Dismiss({ children = 'Cancel' }: { children?: ReactNode }) {
  const { setOpen } = useDrawerContext();
  return (
    <button type="button" onClick={() => setOpen(false)}>
      {children}
    </button>
  );
}

export const ConfirmDrawer = { Root, Trigger, Panel, Title, Dismiss };
```

### 2. Instant Perceived Latency with `useOptimistic` + `useActionState` (Zero `useEffect`)
Compute derived lists during render and project mutations optimistically inside transitions so rapid user actions never block or flicker.

```tsx
// src/components/tasks/task-checklist.tsx
'use client';

import { useActionState, useOptimistic, useState } from 'react';
import { toggleTaskServerAction, type TaskItem } from '@/server/actions/tasks';

export function TaskChecklist({ initialTasks }: { initialTasks: TaskItem[] }) {
  const [filter, setFilter] = useState<'all' | 'open'>('all');

  const [optimisticTasks, applyOptimisticToggle] = useOptimistic(
    initialTasks,
    (current, toggledId: string) =>
      current.map((task) => (task.id === toggledId ? { ...task, done: !task.done } : task)),
  );

  const [errorMsg, dispatchToggle, isPending] = useActionState(
    async (_prevError: string | null, formData: FormData) => {
      const id = String(formData.get('taskId'));
      applyOptimisticToggle(id);
      const res = await toggleTaskServerAction(id);
      return res.ok ? null : res.error;
    },
    null,
  );

  // Derived synchronously during render — NEVER mirror props or filter state via useEffect
  const visibleTasks =
    filter === 'open' ? optimisticTasks.filter((task) => !task.done) : optimisticTasks;

  return (
    <div className="space-y-3" aria-busy={isPending}>
      <div className="flex gap-2">
        <button type="button" onClick={() => setFilter('all')} aria-pressed={filter === 'all'}>
          All ({optimisticTasks.length})
        </button>
        <button type="button" onClick={() => setFilter('open')} aria-pressed={filter === 'open'}>
          Open ({optimisticTasks.filter((t) => !t.done).length})
        </button>
      </div>

      {errorMsg ? <p role="alert" className="text-sm text-red-600">{errorMsg}</p> : null}

      <ul className="divide-y">
        {visibleTasks.map((task) => (
          <li key={task.id} className="py-2">
            <form action={dispatchToggle} className="flex items-center justify-between">
              <input type="hidden" name="taskId" value={task.id} />
              <span className={task.done ? 'line-through opacity-60' : ''}>{task.title}</span>
              <button type="submit" className="text-xs font-medium underline">
                {task.done ? 'Undo' : 'Complete'}
              </button>
            </form>
          </li>
        ))}
      </ul>
    </div>
  );
}
```

## Hard Rules (NEVER)
1. **NEVER use `useEffect` to compute derived state or sync props into `useState`**; derive values inline during render (with `useMemo` only for measured `>1ms` collections) and reset child state cleanly via `key={entityId}`.
2. **NEVER create `index.ts` barrel files (`export * from './...'`) inside application `src/` folders**; import directly from concrete leaf files (`@/components/ui/button`) and configure `experimental.optimizePackageImports` for third-party icon packs.
3. **NEVER wrap React 19 function components in `forwardRef`**; accept `ref` directly in the destructured props object using `ComponentPropsWithRef<'element'>`.
4. **NEVER allow more than 3 behavioral boolean props on a reusable UI component**; split variants into explicit `variant` union types or compound subcomponents (`<Card.Header>`, `<Card.Body>`, `<Card.Footer>`).
5. **NEVER trigger network mutations inside `useEffect` on state change**; invoke mutations directly inside the originating event handler or form `action` transition.

## Verification Gate
1. Search for legacy wrappers and anti-patterns: `rg "forwardRef|\.Provider\b" src/` should return zero matches in React 19 modules.
2. Audit barrel re-exports: `rg "^export \* from" src/` must return zero application-level barrel hubs.
3. Audit effect misuse: inspect every `useEffect` via `rg -n "useEffect\(" src/` and confirm each one synchronizes with an external DOM/WebSocket/timer API rather than calling `setState` on derived React props.
4. Run `pnpm tsc --noEmit` and verify compound components preserve native HTML element attributes and `ref` types.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
