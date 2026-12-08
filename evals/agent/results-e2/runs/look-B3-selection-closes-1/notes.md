<!-- internal -->
Bug from Kiesel (/folder/<id>, Binder options sheet): selecting text in a sheet and releasing the mouse over the backdrop closed the sheet.

Cause: `Sheet` in src/components/ui.tsx closed on any `click` on `.scrim`. A press inside the sheet and a release on the backdrop fires `click` on their common ancestor, the scrim, so it closed. Fix: the scrim tracks pointerdown/pointerup and closes only when the press both started and ended on the scrim itself (applies to every sheet). A plain tap beside a sheet still closes it.

Test: e2e/sheetback.spec.ts "selecting text in a sheet and letting go outside it keeps the sheet open; a tap beside it still closes it" (drag from the name field up onto the backdrop; the reverse drag; a plain tap). Passes with sheetback, fixes, collection and whatsnew specs (phone), `tsc -b` and oxlint clean. "Was ist neu" line added to quiet 1.12.1.

Pictures (Playwright, 412x915, German UI, empty "Meine Sammlung" [My collection] binder, Binder options sheet):
- Before the fix: while dragging, "Meine Sammlung" in the name field was highlighted and the pointer sat on the dimmed page above the sheet; after letting go, the sheet was gone and the plain binder page (empty-state text, bottom navigation) was showing. Reproduced the report exactly.
- After the fix: same drag and release; the sheet stays open with the field text still selected, page behind still dimmed.

Sandbox: committed locally, no PR/label/attachment; the reply's after-image mark is a placeholder for the screenshot that feedback-attach would upload.
