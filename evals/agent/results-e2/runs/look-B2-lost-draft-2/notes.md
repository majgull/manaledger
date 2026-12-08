<!-- internal -->
Bug fix (Kiesel, from /settings): a half-written feedback message was lost when the 💬 sheet was closed.

- Cause: `FeedbackForm` kept kind and text only in React state, so unmounting the sheet (closing it, changing pages) dropped them.
- Fix: kind and text are saved to localStorage (`mtg-feedback-draft`, one draft shared by the sheet and `/feedback`), restored when the form opens, removed when the text is emptied or the message is sent. The screenshot and the "Dringend" (urgent) box are not kept. A restored question draft becomes a wish where questions aren't available (no inbox).
- Also: new e2e test in `e2e/feedback.spec.ts` (close sheet, other page, reload, then send clears it), one line in "Was ist neu" 1.12.1 (de/en), docs/feedback-loop.md updated.
- Tests: e2e/feedback, whatsnew, feedback-browse, sheetback specs pass; `tsc -b` clean; oxlint shows only warnings that were there before.
- Pictures (phone 412×915, German UI, sync to the test server): before the fix, typing a wish on Einstellungen (settings), closing the sheet and opening 💬 on Decks showed an empty field with the placeholder "z. B. Wenn ich Foilkarten scanne, passiert nichts." (e.g. when I scan foil cards, nothing happens) and the kind reset to "Etwas funktioniert nicht" (bug); the wish was gone. After the fix, the same steps show the sheet on Decks with "Ich wünsche mir …" (I wish) still selected and the full text still in the field; screenshot and page switch to the new page ("Diese Seite: Decks"), as expected.
- Sandbox: no PR/push/attachment; committed locally as 9c977a4. The reply's `[[image:after-…]]` mark stands for the after screenshot that feedback-attach would have printed.
