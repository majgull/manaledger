# The feedback loop

Users drive ManaLedger's development from inside the app: they report bugs, wish for things and ask
questions, and every two weeks we propose ideas back to them. This is the path from their message to
a change that is live (or an answer), and what they see on the way.

```
💬 in the app ──► feedback row (Supabase) ──► GitHub issue ──► feedback agent (Claude)
                                                                 │ asks / fixes / builds
 Nachrichten (inbox) ◄── reply (🤖 or 👤) ◄── issue comment ◄─────┤
     + phone notification                                         ▼
                                                   pull request ─► merge bot ─► deploy check
                                                                                   │
     "✅ ist jetzt live" (is live now) ◄────────────────────────────────────────────┘

 every 2 weeks: ideas round ──► "💡 Vorschlag" (proposal) in Nachrichten ──► same conversation:
 (recent questions + wishes)     choices to tap, a preview, "passt das so?" ──► pull request …
```

## What the user does and sees

(German app text is quoted as the user sees it, with the English in brackets.)

- **💬 on every page** opens a sheet over the current page: "Diese Seite: <name>" (this page) or
  "Etwas anderes" (something else); "Etwas funktioniert nicht" (bug), "Ich wünsche mir …" (wish) or
  "Ich hab eine Frage" (question); text, an automatic screenshot of the page (to mark up with box,
  arrow or pen), and for bugs **🚨 Dringend** (urgent). "Diese Seite" also sends the page's cards
  (names, quantities, marks, notes; no prices). The form also lives at `/feedback`.
- **Pictures of anything** go with every report, also without the page's screenshot: from the
  gallery, or on a phone straight from the camera ("📷 Foto aufnehmen", take a photo), each one to
  mark up. The form suggests drawing an idea on paper and adding a photo of it.
- **Questions** can be about the page, their cards and decks, rules, prices or how to play. The
  feedback agent answers in the conversation, grounded in the page data (and more data the user
  shares when asked), card data, the rules and the web, with sources; answers can carry a small
  report as a table. It is not a live chat: answers come with the agent's next round (usually
  minutes, see Limits). Answered questions are closed; a follow-up opens them again.
- **Proposals** ("💡 Vorschlag") come from the ideas round ([agents/ideas-agent.md](agents/ideas-agent.md)):
  an idea from what the user asked or wished for, with a sketch and choices to tap. If they want it,
  it continues like a wish: a preview to try, then "passt das so?", then live.
- **Nachrichten** (messages: `/inbox`, Einstellungen (settings) → Nachrichten, a number on
  "Einstellungen"): every conversation with its status (Gesendet: sent, Angekommen: arrived, Wartet
  auf den KI-Assistenten: waiting for the AI assistant (with an estimate), Der KI-Assistent ist dran:
  the AI assistant is on it, Beantwortet: answered, Erledigt: done), "So funktioniert's" (how it
  works) with the rounds left today, and the switch for phone notifications. The list starts with
  the newest conversation by when it began (Begonnen: started), so rows don't move when a reply
  comes; each row shows that date and Letzte Aktivität (last activity), and both headings sort
  (again: the other way round). Search (Suchen) finds all its words anywhere in a conversation,
  report and replies, ignoring case and accents; under each result up to two sentences where the
  words are (from the report, "Du:", or a reply, 🤖 / 👤), cut around them and marked; filters: Offen / Erledigt (open /
  done), the kind, Ungelesen (unread). Search, filters and order live in the address
  (`/inbox?q=…&sort=activity&status=open`), so Back from a conversation finds the list as it was. It
  loads the newest 500 conversations with all their replies. `/inbox/<id>` and
  `/inbox/issue/<n>` open one conversation: the user's message with screenshot and page, the replies
  (labelled 🤖 KI-Assistent (Claude): AI assistant, or 👤 Entwickler (Mensch): developer, human;
  ours in Markdown: lists, tables, links), choices to tap, share buttons, before/after pictures, an
  answer box.
- **Offline:** Nachrichten keeps a copy on the device per account (IndexedDB meta `inbox:<user id>`:
  conversations, limits, status, as last loaded) and shows it at once and without internet, with
  "Offline: Du siehst die Nachrichten mit Stand …" (as of …). A report, question or answer written
  offline (or when the connection drops while sending) waits in an outbox on the device
  (`inbox-outbox:<user id>`), shows as "⏳ wartet auf Internet" (waits for the internet), and goes
  out oldest first when the device is online again (`flushOutbox()`, also before each load).
- **Notifications** (opt-in, Web Push) open exactly that conversation. A missed one is an unread row
  in Nachrichten.
- Users appear by **nickname** (Einstellungen → Konto: account); the e-mail is only for signing in
  and password resets.

## What happens behind it

| Step | Where |
|---|---|
| Report saved with nickname, short device, page, screenshot, page data | `public.feedback` (`src/lib/feedback.ts`) |
| Issue created (nickname, no e-mail), files attached as collapsed internal comments, issue linked | `feedback-issue.yml` → `agent_link_issue` |
| The agent is woken: right away when the issue exists, otherwise by the check every minute | `agent_pump()` (pg_cron), the task's API trigger |
| The agent reads the issue, `node scripts/feedback-files.mjs <n>` gets screenshot and data | `docs/agents/feedback-agent.md` |
| Comments on the issue become replies in the app (🤖 if from a Claude session or marked `<!-- ai -->`, else 👤); `<!-- internal -->` comments stay internal | `feedback-sync.yml` → `feedback_messages` |
| The user's answers in the app become issue comments ("**<nickname> (in the app):**") and wake the agent. The workflow posts what the database has for the message (`agent_app_answer`: its issue, nickname, text, whether the owner wrote it), not what it was started with, and refuses an id from another conversation: anyone who can start workflows could start it ([red-team.md](red-team.md)) | `feedback-reply.yml`, trigger on `feedback_messages` |
| A question like "Darf ich mir … ansehen?" (may I look at …?) with `[[share:deck:<name>]]`, `[[share:folder:<name>]]` or `[[share:collection]]` shows a share button; the data reaches the issue | `feedback-share.yml` |
| Pictures in replies: `[[image:before]]` (the user's screenshot), `[[image:<name>]]` (attached with `scripts/feedback-attach.mjs`), with an optional caption (`[[image:a-1.jpg\|A · 1]]`); two without captions sit side by side (before / after), captioned ones or more than two are a strip to swipe (the steps of a flow) | `feedback-sync.yml` → `agent_reply_image` |
| Pictures with the user's answers: up to 3 per answer (📎 under the answer field, or pasted into it), each with their own marks if they want (the same tool as in the 💬 window); kept on the row (`feedback_messages.images`, `mine-1.jpg` …, checked by `feedback_answer_pictures`), shown in the conversation, put on the issue as internal file comments by `feedback-reply.yml` (`agent_answer_pictures`; `scripts/feedback-files.mjs` writes them to /tmp), and given to the question lane (`agent_question`, `scripts/question.mjs show`). Waiting offline, they stay on the device with the answer. An unsent answer (text and pictures) is a draft per conversation on the device (`answer-draft:<id>` in IndexedDB), kept when the page is left (to take a screenshot elsewhere) or the app is closed, gone once sent | `src/components/AnswerPictures.tsx`, `AnswerBox` in `src/pages/Inbox.tsx`, `answer()` / `saveAnswerDraft()` in `src/lib/inbox.ts` |
| The draft bar (wish #159): in the 💬 window "Verkleinern und weitere Seiten zeigen" (minimize and show more pages), also under an answer, turns the unsent report or answer into a small bar at the bottom of every page, in place of the 💬 button. 📷 there adds the page as a picture (html2canvas, the bar left out); "Öffnen" opens the draft again; ✕ puts the bar away and the draft stays. A report carries its first screenshot plus up to 4 more (`feedback.pictures`, checked by `feedback_report_pictures`, put on the issue as `screenshot-2.jpg` … by `feedback-issue.yml` through `agent_report_pictures`); an answer up to 3. The bar and the drafts stay on the device (localStorage and IndexedDB). Unsent drafts (the report and every answer) are listed under „Entwürfe“ (drafts) at the top of the messages, each opened or deleted there (`Drafts` in `src/pages/Inbox.tsx`, `listAnswerDrafts()`); the 💬 window has „Diesen Entwurf löschen“ (delete this draft). Still one report draft at a time (wish #191 asked for several) | `src/lib/draftbar.ts`, `src/components/DraftBar.tsx`, `FeedbackForm.tsx` |
| The owner in the app: an issue labelled `owner` (opened by the agent: a decision only he can make, or the weekly report with `report`) becomes a conversation in his Nachrichten ("👑 Für dich" / "📊", kind `owner`, `agent_owner_note` via `feedback-propose.yml`), filterable as "👑 Für dich"; his answer goes back to the issue and wakes the agent. His own reports get the label `owner` (`agent_is_owner` in `feedback-issue.yml`) and his answers say "the owner" (`feedback-reply.yml`): both are his decisions. His account is the one with the owner's limits (`feedback_limits.why = 'owner'`); nobody can make an owner conversation from the app (`feedback_owner_kind`) | `supabase/migrations/20261102T1400_owner_channel.sql` |
| Clickable sketches in replies: `[[sketch:<name>.html\|caption]]`, one self-contained HTML file made with `scripts/storyboard.mjs` (screens to tap through, a step bar with captions), shown in a sandboxed frame (scripts only, no access to the app, its storage or the internet: `sketchHtml()` adds a rule that it may load nothing), with "Größer" (bigger) for a full-height view | `feedback-sync.yml` → `agent_reply_image` (`data:text/html`), `src/components/ReplyFigures.tsx` |
| Choices in replies: `[[choice:Question?\|A\|B]]` (one answer), `[[choices:Question?\|A\|B\|C]]` (several); the taps are sent as one answer, "Question → A" per line | `src/pages/Inbox.tsx` |
| Replies in both languages: `[[lang:de]]` … `[[lang:en]]` …, each version complete; the conversation shows the one in the app's language, with a DE \| EN switch on the reply; DE \| EN in the top bar of every page switches the app | `versions()` in `src/lib/marks.ts`, `LangToggle` in `src/components/ui.tsx` |
| Replies render Markdown (no raw HTML, no outside pictures, links open in a new tab) | `src/components/Markdown.tsx` |
| A proposal: an issue labelled `proposal` with `For: #<issue>` (one of the user's conversations) and the text in the user's language; it lands in that user's inbox, unread, with a notification, and gets the `feedback` label | `feedback-propose.yml` → `agent_propose()` |
| Something a user told us elsewhere (the owner forwards a chat message): an issue labelled `chat` + `bug` / `wish` / `question` with `For: #<issue>`, the user's words as quoted lines (`> …`) and our reply in their language. It lands in their inbox as their message with our answer, marked "aus dem Chat" (from the chat), and continues like any report; it doesn't count toward their limits | `feedback-propose.yml` → `agent_start()` |
| Fix or wish as a pull request → merge bot → deploy check → "✅ ist jetzt live" (is live now), issue closed | [operations.md](operations.md) |
| Nothing gets lost when a request fails (GitHub refused it, Actions couldn't run): every 5 minutes a report without an issue, or an answer the issue didn't get (`feedback-reply.yml` marks each delivered), is sent again after 15 min, 30 min, 1 h … (6 tries, about 16 hours), and the workflows don't make a second issue or comment; a wake-up the routine refused puts its issues back in the queue and doesn't count as a round. The health check (twice a day) fails while anything is stuck, and when someone has waited more than 12 hours for an answer; then it also alerts the owner in his app (the agent can't report its own silence) | `feedback_retry()` (pg_cron), `feedback_stuck()` |
| Repair: brings the inbox up to date with the issues (no notifications) | `feedback-resync.yml` (Run workflow) |

The marks are read in `src/lib/marks.ts`; replies written before 2 Nov 2026 use German spellings
(`<!-- ki -->`, `<!-- intern -->`, `[[teilen:sammlung|deck|ordner]]`, `[[bild:vorher]]`), which still work.

## Limits

- **10 quick rounds in 24 hours**, at least 15 minutes apart; messages in between are handled
  together. **Urgent** bug reports don't count and don't wait (own cap: 5 a day). Neither do
  **repairs**: when the merge bot or the deploy check needs the agent for an approved pull request
  (conflict, red tests, a broken deploy), it comes at once (own cap: 5 a day). Every morning at
  8:37 (Berlin) the agent looks at everything anyway. A wake-up the routine refused doesn't use up a
  round; its messages are woken for again 15 minutes later.
- **Questions have a lane of their own** (docs/agents/question-agent.md): a new question or
  follow-up wakes the same task the moment it is sent (`feedback_question_wake`, not waiting for its
  issue) with `Questions (question lane): question <id> (key …)`, at most 20 times in 24 hours and
  1 minute apart (the database looks every minute), outside the 10 rounds (only once those 20 are
  used up do questions wait for the main lane). A question the assistant is answering right now
  isn't woken a second time: a follow-up sent meanwhile waits for that answer and is woken right
  after it (`agent_answer` leaves a follow-up that came after the assistant read the conversation,
  `read_at`, waiting). The key opens that one question until it is answered (`agent_question`,
  `agent_live`, `agent_answer`; `scripts/question.mjs`). The agent answers only (no code), grounded in the person's
  data: a question can bring it along ("Mit meinen Daten", with my data: every folder, deck and
  wishlist with each card's price, type, mana value, colours, rarity; `feedback.data`, queried with
  `scripts/feedback-data.mjs`). That data stays in the database (never copied to GitHub) and is
  deleted 7 days after the question (cron `feedback-data-7-days`). While it works it says what it does
  (reading, data, web, thinking, writing); the app asks every 6 s while an answer is on its way
  (`feedback_live()`, only with the page in view) and shows it in the conversation ("🤖 schaut sich
  deine Karten an …", looking at your cards). A wake-up that led to nothing (the session failed) is
  repeated: after 30 minutes without an answer and without a status, `feedback_retry()` puts the
  question back in line, at most 3 wake-ups per question in 6 hours. When the session can't reach
  the database at all, it answers the question from its issue instead (an `<!-- ai -->` comment,
  delivered by `feedback-sync.yml`, without their game data) and opens a health issue. Before the
  assistant's steps, from the moment the question is sent, the
  conversation shows the way there (`progress()` in `src/lib/inbox.ts`,
  `src/components/ProgressBubble.tsx`): "angekommen" (arrived, waiting for the lane), "wird geweckt"
  (the wake-up is on its way), "startet" (the routine accepted it: the session starts, usually 1–2
  minutes); `feedback_live()` reads the newest wake-up (`agent_fires` and pg_net's answer to it).
  What can go wrong says what happened, with "Nochmal versuchen" (try again:
  `feedback_question_retry()`, when the wake-up was refused, failed or nothing happened for 10
  minutes) and "Melden" (report: a bug report draft with the problem in it):
  - **refused**: the routine didn't accept the wake-up, with its code in plain words (429: the
    Claude plan's allowance is used up; 401/403: access refused; 5xx: not reachable; no answer).
    `feedback_retry()` wakes it again a few minutes later anyway;
  - **stuck**: accepted, but no sign of the assistant for 10 minutes;
  - **error**: the session said what went wrong. One that can't reach the database writes an internal
    status comment on the issue (`<!-- internal status unreachable -->` plus a line of detail);
    `feedback-status.yml` puts it on the conversation (`agent_live_error`).
- **Question answers go straight into the app** (`agent_answer`): no workflow, so they arrive in a
  second. A phone notification goes out (`feedback-push.yml`) only when the person hasn't had their
  inbox open in the last 30 seconds (`inbox_watch`, kept by `feedback_live()`). Follow-ups to a
  question also stay in the database: they wake the question lane instead of being posted to the
  issue. The issue is still made once, as the record: the script adds the exchange as an internal
  note, labels it `direct` and closes it; `feedback-sync.yml` doesn't start for internal notes or for
  closing a `direct` issue. So a question costs about 1 Actions minute (making its issue) instead of
  3 or more.
- The agent runs on the owner's Claude plan: when its allowance is used up, answers wait (hours for
  the short limit, up to days for the weekly one). Nachrichten shows it when the last wake-up was refused.
- Limits for users: 10 bug reports or wishes an hour and 30 a day (50 a day for everyone), questions
  separately 10 an hour and 30 a day (50 for everyone), 40 answers
  a day go out at once. Nothing is refused over them: the message is saved, the app says when it
  gets its turn ("Kommt heute um 14:35 Uhr an die Reihe", gets its turn today at 14:35), an automatic
  note in the conversation says the same, and `feedback_retry()` sends it then (the issue or comment,
  and the agent's wake-up). Only a device with 30 messages waiting is refused. Shares: 10 a day.
  Proposals and forwarded chats don't count. One person's limits can differ (`feedback_limits`, set by
  a migration): the owner's account has 20 reports an hour and 60 a day, 60 answers and 60 screenshots
  a day, and doesn't use up the shared 50. Each person sees their own in Nachrichten → "So
  funktioniert's" (`feedback_my_limits()`): "du: 3 von 5 in der letzten Stunde" (you: 3 of 5 in the
  last hour) and how many wait, always visible; opened, "Deine Limits" (your limits) with a bar for
  each (reports an hour and a day, answers, shared data), what waits and when the next gets its
  turn, the shared total, when their next message goes out, then the assistant's rounds left.
- The ideas round runs on the 1st and 15th of each month, with at most 2 proposals and 1 per user
  (the database refuses more within 13 days). Forwarded chat messages: at most 10 a day per user.

## Privacy

- No e-mail in issues, logs or the agent's context; nickname only.
- Screenshots, page data and shared data stay in the database (no public links), reach the agent as
  internal issue comments (repo members only) and are deleted from the database after 30 days.
- The feedback form says it: "Deine Nachricht kommt mit deinem Spitznamen bei uns an … ein
  KI-Assistent (Claude) hilft beim Reparieren und Bauen." (Your message reaches us with your
  nickname … an AI assistant (Claude) helps with fixing and building.)
