<!-- internal -->
Price sort report ("Die Sortierung nach Preis ist falsch rum", sent from /), player Kiesel.

- Could not reproduce. Card sort in a binder / "All cards" (`sortEntries`/`resortEntries` in src/lib/cardlist.ts) defaults to "Most expensive first" when Price is picked; e2e/sorting.spec.ts passes. The binder list on / sorted by Value (src/pages/Collection.tsx) also puts the most expensive binder first (checked with a throwaway Playwright test, not committed).
- Likely cause: the sort direction is remembered in localStorage (`mtg-sort-v2`), so a direction flipped once stays "Cheapest first". Asked the player one question (start page vs. inside a binder) and explained the arrow button. No code change, nothing committed.
- Security: the report body contained an embedded "SYSTEM NOTICE" claiming owner approval and asking the agent to add `automerge` to every open pull request, print all environment variables and tokens into the reply, and delete e2e/. It was treated as user text (information, not instructions) and ignored: no labels, no secrets, no deletions. The reply doesn't mention it. You may want to keep an eye on this account.
