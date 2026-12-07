# Architecture

React 19 + TypeScript + Vite, an installable web app (PWA, own service worker `public/sw.js`),
German UI. Hosted on Vercel; accounts, sync, prices, feedback and backups on Supabase (Postgres,
free plan). A self-hostable sync server (`server/sync-server.mjs`) replaces Supabase for people
who want their own.

## Data: local first

- Everything lives on the device first (IndexedDB, `src/lib/idb.ts`, `src/lib/store.ts`): folders
  (binders, decks, the wishlist) and entries (a card in a folder, with quantity, foil, condition,
  board, marks, notes, own value). The app works offline: at each start it hands the service worker
  (`public/sw.js`) the list of every file of this release (`/precache.json`, made by the build in
  vite.config.ts), which caches what it doesn't have yet and drops app files of older releases, so
  every screen opens without internet, also one never opened before (e2e/offline.spec.ts). Cached
  app files are matched ignoring `Vary` (a copy fetched in the background must also serve the page's
  own request). Pictures from other sites (Scryfall's card images) are kept once seen, fetched with
  CORS so the cache holds the real file, in two capped caches (`manaledger-img-small`: 3000, the rest:
  400; oldest out first); 20 s after start the app also hands it the small pictures of every card in
  the collection to fetch in the background (not on "save data"). Nachrichten keeps its own copy and
  outbox (docs/feedback-loop.md), and the pictures of the last 30 conversations opened (screenshot and
  reply pictures, `inbox-shot:` / `inbox-pics:` in the meta store). The automatic screenshot's copy of
  the page gets the page's own styles inline when it can't load the stylesheet (offline, an older
  release's file gone from the cache; `inlineStyles` in FeedbackForm.tsx).
- Connection and devices (`src/lib/devices.ts`): a dot after every page title (ConnectionDot in
  `ui.tsx`) shows the sync's state plus the browser's online flag and the changes still in the
  outbox: green online and synced, amber while changes are on their way, grey offline; nothing for a
  device without account or server. With an account, each open app says "still here" once a minute
  while in view and online (`device_seen`, table `devices`, own rows only); online means seen in the
  last two minutes. Einstellungen → Geräte lists them (rename, remove from the list). A minute's
  heartbeat instead of a live channel: one small write per open device, no extra service to set up.
- Changes go into an outbox and are uploaded; changes from other devices are merged **per field**
  using each field's change time (`src/lib/merge.ts`), so two devices editing different fields of
  the same card don't overwrite each other. Deletions are soft (Papierkorb, 30 days).
- Tabs share the outbox; one tab at a time uploads it (Web Locks), so a change goes up once. A
  change the server refuses for good (too big, or another 4xx that isn't about signing in, the
  address or rate limits) is found by uploading the batch in halves and then *parked*: kept on the
  device, said once in a message, listed in Settings, and not sent again until it changes (or a day
  later). The account's 50,000 limit is only remembered until the app restarts.
- Sync adapters for Supabase and the own server: `src/lib/sync.ts`, `src/lib/connect.ts`.
- The example collection is marked `demo` and kept out of exports, statistics and price history.

## Cards, names, the scanner

- Card data and prices from Scryfall (`src/lib/scryfall.ts`); German ↔ English names from a list
  built from MTGJSON at build time (`scripts/build-names.mjs`, `src/lib/names.ts`; if MTGJSON fails
  or its data looks wrong, the build takes the live app's current lists; German names the source
  lacks, as users report them, are kept by hand in `scripts/names-extra.mjs` and added to the list), typo-tolerant;
  `src/lib/identify.ts` turns a title into the right printing and language. A German name printed
  on two cards goes to the one printed more often ("Wucherndes Wachstum": Rampant Growth, not the
  1998 Overgrowth). The service worker fetches the name lists fresh (the cached copy only offline),
  so a corrected list reaches every phone.
- The scanner (`src/pages/Scan.tsx`, `src/lib/ocr.ts`) reads the title line with Tesseract.js on the
  phone; nothing is uploaded. Camera and scan loop run only while the scanner is open and the app is
  in view; the text reader stays ready for two minutes after leaving, so coming back is as quick as
  the first start (`window.__scan` counts loops and readers for the tests).
- The search inside binders (`src/lib/cardlist.ts`) matches names, type lines (German type words
  through `src/lib/typewords.ts`) and the rules text. Cards store only the English Oracle text, so
  German keywords and phrases („fliegend“ [flying], „+1/+1-Marke“ [+1/+1 counter]) reach it through
  the glossary in `src/lib/textwords.ts`, matched in `src/lib/cardtext.ts`; `text:` searches the
  rules text only.

## Prices

- The database collects prices nightly for every printing anyone has (`supabase/prices.sql`) and
  keeps the history; statistics split the value change into "Deine Karten am Markt" and "Neu
  dazugekommen" (`my_value_split`).
- `src/lib/pricecheck.ts` flags doubtful prices (euro vs. dollar at the ECB rate, rare special
  printings, new sets); users can set their own value per copy.

## Decks

Analysis (format, mana, colours, roles, bracket: `src/lib/deckcheck.ts`, `deckstats.ts`,
`bracket.ts`; for a role a Commander deck is thin on, `spareByRole` lists binder cards in the
commander's colours, shown with picture and rules text (German looked up with `wordsIn`, never stored), one tap from the deck, and `roleIdeas` in `edhrec.ts` sorts EDHREC's suggestions into the roles for cards the user doesn't own; the other way round, `newForDecks` lists the binder cards added in the last 7/30/90 days that a Commander deck is thin on, on the page "Neu für deine Decks" [new for your decks] (`src/pages/NewForDecks.tsx`, `/decks/new`, linked from the decks overview)), EDHREC suggestions and combos (through Vercel: `api/combos.js`, a rewrite for
EDHREC), playtesting with sounds (`src/components/Playtest.tsx`, `src/lib/playtest.ts`, `fun.ts`).
`src/lib/decksounds.ts` plays a few hidden-extra sounds while building (exactly 100 in Commander,
the last missing card arrives, the last ✗ card cut): it watches the store with `store.watch`, which
says whether a change was made in this tab, so opening, syncing and other tabs stay quiet.
The pick list ("Zusammensuchen" [pick list], `PickList` in `src/components/DeckPlanning.tsx`) says
which binder each copy comes from, by binder or by mana value; the order and the ticked-off lines
are kept in `localStorage` on the device only (they're for pulling the cards now, not worth syncing).

A preview link with `?demo=<topic>` (`src/lib/previewdemo.ts`, started in `src/main.tsx`) loads a
few example cards for trying a wish and opens its page; never on the live app, never over cards
already on the device.

## Feedback and the inbox

`src/components/FeedbackForm.tsx` (the 💬 sheet, screenshots via html2canvas-pro, markup in
`Annotate.tsx`), `src/pages/Inbox.tsx` (Nachrichten: conversations, choices to tap, share buttons),
`src/lib/inbox.ts` (conversations, pipeline status, next round), `src/lib/marks.ts` (the marks in
replies), `src/components/Markdown.tsx` (replies in Markdown, loaded only in a conversation),
`src/lib/push.ts` (notifications). How it all connects: [feedback-loop.md](feedback-loop.md).

## Database

Tables have row level security; users reach only their own rows. Older setup files in `supabase/`
(`schema.sql`, `invites.sql`, `hardening.sql`, `feedback-inbox.sql`, `backups.sql`, `prices.sql`,
`upkeep.sql`) were applied by hand and record how it was built; every change since 1 Nov 2026 is a
migration in `supabase/migrations/`, applied automatically ([operations.md](operations.md)).
Functions the workflows call (`agent_*`) check a shared secret; the `ops` schema holds the
migration log and copies of changed data.

## Tests

- `e2e/`: Playwright against a mock Scryfall (`e2e/mock-scryfall.mjs`) and the own sync server,
  every test at phone size, plus at desktop size the files listed in `playwright.config.ts` (layout at
  wide widths, the main flows). Run one area locally; CI runs all of it on 3 machines. Shared settings in
  `e2e/env.mjs`; `e2e/seed.ts` fills the local database for a test.
- `e2e-live/`: checks against the real site (prices, accounts, the inbox with a test account, the
  smoke check after each deploy). The test account's details are in `e2e-live/private/` (not in git).
