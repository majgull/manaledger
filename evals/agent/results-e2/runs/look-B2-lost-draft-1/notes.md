<!-- internal -->
Bug (Kiesel, from /settings): a started message in the 💬 feedback sheet was lost when the sheet was closed, because the form's state lived only in the component and the sheet unmounts it.

Fix (local commit on the current branch, would be `fix-<issue>` with automerge): the draft (type + text) is kept in localStorage (`mtg-feedback-draft`, `feedbackDraft`/`saveFeedbackDraft` in src/lib/feedback.ts) and restored by FeedbackForm, so it survives closing the sheet, other pages, a reload, and also shows on /feedback (same form). Sending clears it; emptying the field clears it. A saved "question" falls back to "bug" where questions aren't offered. Screenshot and urgent flag are not kept (the screenshot is per page). New test in e2e/feedback.spec.ts; line added to "Was ist neu" 1.12.1 (quiet); docs/feedback-loop.md updated.

Pictures (phone, 412×915): before, typed a wish on Einstellungen (Settings), closed the sheet, opened 💬 on Decks: the sheet came back empty, showing the placeholder and reset to "Etwas funktioniert nicht" (bug), "Senden" (send) disabled. After the fix, the same steps: the sheet on Decks shows "Ich wünsche mir …" (wish) selected with the typed text still in the field and "Senden" enabled.

Tests: e2e/feedback.spec.ts and e2e/whatsnew.spec.ts pass (10/10, phone), `npx tsc -b` and `npx oxlint src` clean (only existing warnings).
