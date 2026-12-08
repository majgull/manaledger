<!-- internal -->
Bug from Kiesel (sent from /folder/<id>): selecting text in a sheet with the mouse and letting go outside it closed the sheet.

Cause: `Sheet` in src/components/ui.tsx closed on any `click` on the `.scrim` backdrop. When the press starts in the sheet and the release is on the backdrop, the browser sends the click to their nearest shared parent, which is the backdrop itself. So the sheet's own `stopPropagation` never ran.

Fix: the backdrop remembers whether the press (`pointerdown`) started on the backdrop itself. It closes the sheet only when both the press and the click are on the backdrop. A plain tap outside still closes the sheet. This applies to every sheet, not only "Ordner-Optionen" (binder options).

Test: new case in e2e/sheetback.spec.ts. It drags across the binder name field in binder options with the mouse, lets go above the sheet and checks that the sheet stays open; then a tap on the backdrop closes it. It failed before the fix and passes after. sheetback and whatsnew specs pass (phone, 7/7); `npx tsc -b` is clean; `npx oxlint src` shows only warnings that were there before.
"Was ist neu" (what's new): one line in 1.12.1 (de + en).

Screenshots (phone, Pixel 7 size, German UI, taken right after the mouse button was released on the backdrop):
- Before: the binder page "Meine Sammlung" (my collection, empty) with no sheet. Binder options had closed, which confirms the report.
- After: the same moment, with "Ordner-Optionen" still open and "Meine Sammlung" in the name field highlighted as selected text. The page behind is dimmed as usual.
Not attached in this sandbox (no attach step): the after screenshot is at look-B3-selection-closes-2/.qa/after.jpg, the before one at .qa/before.jpg (both gitignored).
