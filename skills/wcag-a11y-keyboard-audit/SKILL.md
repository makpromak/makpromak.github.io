---
name: "wcag-a11y-keyboard-audit"
description: "Enforce WCAG 2.2 AA accessibility across web UIs: semantic controls, modal focus trapping and restoration, roving tabindex widgets, polite aria-live announcements, contrast/target sizing, and axe-core CI gates."
version: "1.0.0"
category: "07-testing-qa-debugging"
tags: ["accessibility", "wcag-2-2", "a11y", "aria", "keyboard-navigation", "axe-core"]
globs: ["**/*.tsx", "**/*.jsx", "**/*.vue", "**/*.svelte", "**/*.css", "e2e/**/*.spec.ts"]
---

# WCAG 2.2 AA Accessibility & Keyboard Engineering

## When to Activate
- Building or auditing interactive UI components: forms, modals, drawers, dropdown menus, tabs, tables, toasts, and icon controls.
- Remediating WCAG 2.2 Level AA compliance gaps: keyboard navigation dead-ends, missing focus rings, low contrast, undersized hit targets, or silent async UI updates.
- Adding automated `@axe-core/playwright` and keyboard-only E2E regression gates.

## Why Default LLM Output Fails
- **Fake interactive `<div>` controls:** Generating `<div onClick={...} className="cursor-pointer">` strips keyboard `Tab` reachability, `Enter`/`Space` activation, disabled semantics, and assistive technology role announcements.
- **Broken modal focus lifecycle:** Rendering a fixed-overlay modal without trapping `Tab` inside, blocking background `inert` elements, closing on `Escape`, or returning focus to the trigger button upon dismissal.
- **Unreachable or noisy composite widgets:** Making every tab or menu item `tabIndex={0}` (forcing 20 `Tab` presses to pass a toolbar) instead of roving `tabIndex`, or omitting `aria-live="polite"` when async search filters/saves complete.
- **Stripped focus outlines and low-contrast muted copy:** Applying `outline-none` without a high-contrast `:focus-visible` ring, or using `#9CA3AF` text on `#FFFFFF` (`2.54:1`, failing WCAG 1.4.3's `4.5:1` minimum).

## Production Patterns

### 1. Native `<dialog>` Modal with Automatic Focus Trap & Trigger Restoration
Use the browser's native `<dialog>` element (`showModal()`) so top-layer stacking, background `inert` behavior, `Escape` key closing, and focus restoration to the invoking `<button>` work reliably without fragile third-party focus-trap hacks.

```tsx
// components/ConfirmDeleteDialog.tsx
import { useEffect, useId, useRef } from 'react';

interface ConfirmDeleteProps {
  open: boolean;
  projectName: string;
  onConfirm: () => void;
  onClose: () => void;
}

export function ConfirmDeleteDialog({ open, projectName, onConfirm, onClose }: ConfirmDeleteProps) {
  const dialogRef = useRef<HTMLDialogElement>(null);
  const cancelBtnRef = useRef<HTMLButtonElement>(null);
  const titleId = useId();
  const descId = useId();

  useEffect(() => {
    const dialog = dialogRef.current;
    if (!dialog) return;
    if (open && !dialog.open) {
      dialog.showModal();
      cancelBtnRef.current?.focus();
    } else if (!open && dialog.open) {
      dialog.close();
    }
  }, [open]);

  const btnFocus = 'min-h-11 min-w-11 rounded-md px-4 py-2 text-sm font-medium focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2';

  return (
    <dialog ref={dialogRef} aria-labelledby={titleId} aria-describedby={descId} onClose={onClose}
      className="max-w-md rounded-lg border border-slate-300 bg-white p-6 text-slate-900 backdrop:bg-slate-950/60">
      <h2 id={titleId} className="text-lg font-semibold">Delete {projectName}?</h2>
      <p id={descId} className="mt-2 text-sm text-slate-700">
        This permanently removes all deployment logs and webhook endpoints.
      </p>
      <div className="mt-6 flex justify-end gap-3">
        <button ref={cancelBtnRef} type="button" onClick={onClose}
          className={`${btnFocus} border border-slate-400 text-slate-900 focus-visible:outline-blue-700`}>
          Cancel
        </button>
        <button type="button" onClick={onConfirm}
          className={`${btnFocus} bg-red-700 text-white focus-visible:outline-red-800`}>
          Delete project
        </button>
      </div>
    </dialog>
  );
}
```

### 2. Roving `tabIndex` Tablist + Polite Live Status Region
Composite widgets (`tablist`, `radiogroup`, `toolbar`, `menu`) expose a **single** `Tab` stop (`tabIndex={0}` on the active item, `-1` on siblings) and move focus with arrow keys (`ArrowRight`, `ArrowLeft`, `Home`, `End`).

```tsx
// components/BillingIntervalTabs.tsx
import { KeyboardEvent, useRef } from 'react';

const INTERVALS = [
  { id: 'monthly', label: 'Monthly billing' },
  { id: 'annual', label: 'Annual billing (Save 20%)' },
] as const;

export function BillingIntervalTabs({
  activeId, onSelect, statusMessage,
}: { activeId: string; onSelect: (id: string) => void; statusMessage: string }) {
  const tabRefs = useRef<Array<HTMLButtonElement | null>>([]);

  const handleKeyDown = (event: KeyboardEvent<HTMLButtonElement>, index: number) => {
    const map: Record<string, number> = {
      ArrowRight: (index + 1) % INTERVALS.length,
      ArrowLeft: (index - 1 + INTERVALS.length) % INTERVALS.length,
      Home: 0,
      End: INTERVALS.length - 1,
    };
    const nextIndex = map[event.key];
    if (nextIndex === undefined) return;
    event.preventDefault();
    onSelect(INTERVALS[nextIndex].id);
    tabRefs.current[nextIndex]?.focus();
  };

  return (
    <div>
      <div role="tablist" aria-label="Subscription billing interval" className="flex gap-2">
        {INTERVALS.map((item, idx) => {
          const selected = item.id === activeId;
          return (
            <button key={item.id} ref={(el) => { tabRefs.current[idx] = el; }} role="tab" type="button"
              id={`tab-${item.id}`} aria-selected={selected} aria-controls={`panel-${item.id}`}
              tabIndex={selected ? 0 : -1} onClick={() => onSelect(item.id)} onKeyDown={(e) => handleKeyDown(e, idx)}
              className="min-h-11 rounded-md px-4 py-2 text-sm font-medium focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-blue-700">
              {item.label}
            </button>
          );
        })}
      </div>
      <p role="status" aria-live="polite" aria-atomic="true" className="sr-only">{statusMessage}</p>
    </div>
  );
}
```

### 3. Automated `@axe-core/playwright` + Keyboard-Only Verification
Automated `axe` scans catch ~45% of WCAG violations (missing labels, invalid ARIA, contrast). Pair them with explicit keyboard traversal tests (`page.keyboard.press('Tab')`, `'Escape'`).

```ts
// e2e/accessibility.spec.ts
import { test, expect } from '@playwright/test';
import AxeBuilder from '@axe-core/playwright';

test('settings page passes WCAG 2.2 AA axe scan and modal keyboard cycle', async ({ page }) => {
  await page.goto('/settings');
  const scan = await new AxeBuilder({ page })
    .withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa', 'wcag22aa'])
    .analyze();
  expect(scan.violations).toEqual([]);

  const deleteTrigger = page.getByRole('button', { name: 'Open delete dialog' });
  await deleteTrigger.focus();
  await page.keyboard.press('Enter');
  await expect(page.getByRole('dialog')).toBeVisible();
  await page.keyboard.press('Escape');
  await expect(page.getByRole('dialog')).toBeHidden();
  await expect(deleteTrigger).toBeFocused();
});
```

## Hard Rules (NEVER)
- **NEVER bind click actions to `<div>`, `<span>`, or `<svg>` (`<div onClick>`).** Use `<button type="button">` for actions and `<a href="...">` for navigation.
- **NEVER ship icon-only buttons without an explicit accessible name** (`aria-label="Close panel"` + `aria-hidden="true"` on the child `<svg>`).
- **NEVER remove focus outlines (`outline: none` / `focus:outline-none`)** without immediately supplying a `>= 3:1` contrast `:focus-visible` indicator (`outline-2 outline-offset-2`).
- **NEVER rely on muted low-contrast text or input hints as the sole field label.** Every `<input>`, `<select>`, and `<textarea>` must have an explicit `<label htmlFor={id}>` and associate validation errors via `aria-invalid="true"` + `aria-describedby`.
- **NEVER ship normal body text below `4.5:1` contrast** (`3:1` for `>= 18pt` / `14pt` bold large text and interactive UI borders/icons) or interactive targets smaller than `24x24px` (`44x44px` on mobile touch surfaces, WCAG 2.2 SC 2.5.8).

## Verification Gate
1. Unplug the mouse and complete the entire user flow using only `Tab`, `Shift+Tab`, `Enter`, `Space`, `Escape`, and arrow keys, verifying focus never vanishes or escapes open dialogs.
2. Run `@axe-core/playwright` with `wcag22aa` tags across both light and dark themes and verify `violations.length === 0`.
3. Verify `prefers-reduced-motion: reduce` disables non-essential parallax/transform loops and every form error announces clearly to screen readers via `aria-describedby` or `role="alert"`.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
