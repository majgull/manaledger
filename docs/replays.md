# Replays: how the app is made, shown with real conversations

`/replays` ("How it's made", "So entsteht die App") explains, for people who don't use the app, how it
is built, as a short case study in the owner's words: the numbers (measured from the issue, pull
request and test history by `scripts/loop-metrics.mjs` into `src/pages/made-metrics.json`, with
intervals; never anything from players' messages: [metrics.md](metrics.md)), who does what and who decides
what (from CLAUDE.md), the way from a message to live, the replays, each rule marked by whether code
enforces it ("Code", "Partly code", "Instruction") with the biggest gap, what went wrong and what
changed (from [decisions.md](decisions.md)), and the limits. That text is in `src/pages/made.ts`, in
English and German: when a rule or a check changes, change it there too; the figures change by
collecting again (metrics.md).
It works without an account and without the repository being public: everything it shows is a static
file. The demo edition links to it from the start page, the tour and the 💬 form ([demo.md](demo.md));
the app itself doesn't link to it. A replay link doesn't open the welcome tour.

A replay (`/replay/<id>`) shows two columns (one after the other on a phone):

- **What the player saw:** pictures of the app (`scenes`): the page, 💬 with the screenshot the app
  took by itself and the player's marking, the message written; then the conversation as it looks in
  Nachrichten (messages), with the time between messages and the assistant's before/after pictures.
- **Behind the scenes:** every moment in order with its time: the automation's steps (the budget
  guard, the health check, the merge bot, the deploy check), the assistant's notes, and for a pull
  request its files with lines added and removed and the few lines that matter, never the whole diff.
  What the player saw shows there as a one-line mark.

## Files

- `public/replay-data/index.json`: the replays' ids, in the order the list shows them. (Not under
  `public/replays/`: Vercel would serve that folder's `index.json` at the page's address.)
- `public/replay-data/<id>.json`: one replay (the shape is `Replay` in `src/lib/replays.ts`). `source`
  names the issues and pull requests it came from, for us; the page doesn't show it.
- `public/replay-data/<id>/`: its pictures. A step's `shot` is the player's screenshot, shown with their
  message and wherever a reply says `[[image:before]]`; other pictures are named in a step's `images`
  and placed by the reply's `[[image:<name>]]` marks, as in the app.
- `src/pages/Replay.tsx` (the overview and the replay), `src/lib/replays.ts` (types, loading, the
  gaps between steps, drawing the diff).

## Privacy: what a replay may hold

A replay is made only from a conversation whose player agreed to it, and holds:

- **No names.** The player is "Spieler A" (Player A); the owner is "the owner"; the assistant is
  "🤖 KI-Assistent (Claude)" as in the app.
- **No real data.** Every picture is taken again on fixture cards (below), never the player's own
  screenshot or cards. Page data and shared data stay out.
- **No way into the repository:** no links, no issue or pull request numbers, no session ids.

`node scripts/replay.mjs check` (CI runs it) fails on e-mail addresses, links, `#123` numbers,
session ids, comment marks, missing pictures and files not in the index. It can't know every
nickname: read each replay whole before it goes in.

## Making one

1. **Draft:** `node scripts/replay.mjs draft <issue>` pulls the issue, its comments and the pull
   requests that name it into `/tmp/replay-<issue>.json`, already redacted (the reporter's nickname
   → "Player A", links and numbers gone) and with each pull request's files and full patch.
2. **Curate** into `public/replay-data/<id>.json`:
   - Keep the steps that tell the story; add the automation's steps that don't appear on the issue
     (a round the budget guard stopped, a health alert) from the pull request's notes or the
     workflow runs.
   - Write the player's words in both languages with `orig` set to theirs, and replies in both
     with `[[lang:de]]` / `[[lang:en]]`; mark a reply translated for the replay with `translated`.
   - Cut the diff to the hunks that show the fix and its test (a dozen lines or so), with
     `--- <path>` before each file. Say in the hood's `note` what the reader would otherwise miss
     (why this way, which checks ran).
   - `total`: one line from the report to live, with where the time went (waiting its turn, a
     budget pause, minutes of work). `pictures`: one line on how the pictures were made.
   - `scenes`: the page, 💬 with the screenshot marked, the message written. An automation message
     the player got in the app (the deploy check's "✅ live") gets `toPlayer`.
3. **Pictures:** write a spec in `scripts/replay-shots/` that seeds fixture cards (wrapped in
   `withImage`, so they show their real, public Scryfall images; this needs `cards.scryfall.io`
   reachable) and photographs
   the screen with the app in English (most visitors don't read German; name decks in English too).
   `pick-list.spec.ts` is the example: the page, then 💬 opened on it, the screenshot marked where
   the player meant (💬 hides while a panel is open, so it's taken from the page under it) and the
   player's words typed in. Take "before" on a build of the commit before the change (the version
   the player had), "after" on the change:
   ```bash
   git worktree add /tmp/before <commit before the fix> && ln -s "$PWD/node_modules" /tmp/before/
   ```
   ```bash
   (cd /tmp/before && node e2e/build.mjs && npx vite preview --port 4174)
   ```
   ```bash
   SHOT=before APP_URL=http://localhost:4174 npx playwright test --config scripts/replay-shots/playwright.config.ts <id>
   ```
   Then the same with `SHOT=after` against the current build on port 4173.
4. Add the id to `index.json`, run `node scripts/replay.mjs check` and `e2e/replay.spec.ts`.
