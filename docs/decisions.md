# Decisions

Why things are the way they are. Newest first; one short record each. Add one when a choice would
otherwise be made again (or undone) without knowing why.

### 2026-12-08 · Answers from the app count as the database has them, not as GitHub shows them

A red-team of the gates (docs/red-team.md) found the player's answer and the owner's yes could be
forged: `feedback-reply.yml` can be started by anyone who can start workflows, and it posted the
dispatch's own name and text, with the owner's mark for any real message id of his. The merge bot
trusted the comment. Now the workflow posts the database's row for that id, on its own issue only,
and the bot reads the answer from the database (`agent_app_answer`): only a signed-in user writes
those rows, in their own conversation, and the agent has no key for them. Same red-team: migrations
that change who may read a table or delete or rewrite existing data now wait for the owner (the rules
already said so; the code didn't), and the type check, lint and test build settings are guarded.
Rejected: signing the comments (a key the workflow holds is a key anyone who can edit the workflow
holds); dropping `workflow_dispatch` from the reply workflow (the database starts it that way).

### 2026-12-08 · Only what the merge bot merged goes live, checked by who moved main
The agent works with the owner's GitHub token, which can merge a pull request through GitHub's API,
past every gate; the deploy only refused commits whose committer wasn't GitHub, which such a merge
passes (and whoever pushes sets that name). Now the deploy reads GitHub's record of who updated main
(`main-guard.cjs`): anything not done by the merge bot alerts the owner in his app, and holds the
build only if it changed the app. That last part is so it can't slow the loop: an owner's edit of a
doc on github.com is reported and built with the rest; against the history, 107 of the 110 pull
requests merged up to 8 Dec were the bot's (the owner's own included, which the measured records'
96 leave out) and the hand merges were all on 1–2 Nov, so nothing since would have been held. Rejected:
holding every update not made by the bot (the 7 Nov doc edit would have held the next fixes);
branch protection (not on the free plan for a private repository); a separate GitHub identity for
the agent without merge rights, which would close the gap rather than narrow it (with the owner's
token the agent could still move the `live` tag past its merge or close the alert, and a migration
or workflow in such a merge acts before anyone reads it), but changes how the agent is set up and
is left for later (#284). A forced deploy runs the check too, so forcing can't hide a merge.

### 2026-12-08 · The loop's figures are measured, with their uncertainty, from anonymous records

The page's numbers were counted by hand once and mixed groups: "35 conversations with players"
included the owner's own and forwarded chats; only 13 came from players (2 of them). Now
`scripts/loop-metrics.mjs` computes them from the history with written rules (docs/metrics.md),
every exclusion counted, intervals on every figure, and test failures sorted by cause (141 of 155
failed runs were the machinery, mostly GitHub Actions out of minutes, not the code). Two steps, collect and analyse, so the
anonymous records can be published and anyone can recompute the figures or try other rules; a test
checks that the page shows exactly what the records give. Rejected: a dashboard over live data
(needs access to the private history, and the figures would change under the reader); more decimal
places or percentages without intervals (n is too small for them to mean anything).

### 2026-12-08 · The agent can't change its own guardrails without the owner
The agent writes the code, the tests and the pull requests, and the merge bot merged what was green.
So it could also have changed the merge bot, the workflows, its own rules and instructions, or
deleted a failing test, in a pull request like any other: the biggest gap the case study named. A
review asked why it was still open once known. Now the merge bot holds such a pull request and asks
the owner in his app; only his answer there counts, because the agent pushes with the owner's GitHub
token, so a label or a comment on GitHub can't tell him and the agent apart. The bot reads the
answer for a plain yes (and no "no"), and a yes counts only for the commits it saw. The cost: a few
questions a month to the owner, more on busy days. What it doesn't catch: a test weakened without
fewer check lines (a looser assertion), or a guardrail moved into a file it doesn't watch; those
stay with the tests and the reviews. Dependabot's updates don't wait: they aren't the agent's.

### 2026-12-07 · A wish merges only after the player answered its preview
"Passt?" (is this right?) before a wish goes live was only in the agent's instructions, the kind of
rule the pictures for bug fixes showed can slip. Writing up how the loop works made it plain that
the page would claim something no code enforced. So the merge bot now holds a player's wish or
proposal until they have written in the app since its pull request was opened, and takes
`automerge` off when they haven't, so a "not quite" is read by the agent before anything merges.
It checks that they answered, not what they said: whether the answer is a yes stays the agent's
judgment. The owner's own wishes don't wait, and an answer from the owner in the app counts too.
Against the history, counted by hand: 5 of the 7 players' wishes and proposals merged before this had an answer
after their pull request; the other 2 were steps of a large feature the owner approved in a
session outside the app, which now has to come as his answer in the app.

### 2026-12-07 · The demo is a build of the same code, not a copy
The public showcase must not freeze, and the friends' app keeps its jokes. A fork or a branch would
fall behind, and a runtime switch would ship the friends-only parts to strangers. So one codebase,
built twice: `VITE_EDITION=demo` makes `__DEMO__` a build-time constant, the friends-only code is
dropped from the demo bundle, and a CI check greps the built files for its words (docs/demo.md).
The demo sends nothing and has no account: no cost, nothing to abuse, no data from strangers.
It has its own name, so nothing personal of the friends' app shows.

### 2026-12-07 · Replays show the loop with curated static files, not live access
To show people outside the app how ManaLedger is built, the owner wanted real conversations, not a
live chat: a live assistant for strangers costs money, can be abused, and a "bring your own key"
field asks for trust a closed-source page can't earn. So `/replays` plays back a few curated
conversations from static files (docs/replays.md). The repository stays private: a pull request
shows as its files, line counts and a few key lines copied into the replay, which reads better
than the whole diff anyway. Pictures are taken again on fixture cards, players are "Player A".

### 2026-11-17 · A silent agent alerts the owner after 12 hours, not 36
The two-week evaluation (#199) found the free tiers were fine but the agent itself was not: it did
not run on 15 and 16 Nov and users waited up to 1.9 days with no alarm (by the later records: a player's wish 37 hours for a
first reply). The agent can't report its
own silence, and a health issue only reaches the agent, so the health check (now twice a day) opens
an issue labelled `owner` that reaches the owner's app once anyone has waited 12 hours. Only the
routine's run history shows why a run didn't happen, so the alert points there.

### 2026-11-04 · Replies in both languages, switched in the app
The owner reads English, another user gets German, and either may want the other. A translation button
would need a translation service (an account, a key, a limit) or a browser that has one built in
(only recent Chrome). Instead the assistant writes each reply in both languages (`[[lang:de]]`,
`[[lang:en]]`): the app shows the one in its language, a DE | EN switch on the reply flips it at
once, and DE | EN in the top bar switches the whole app. Works offline and in every browser, costs
only some more words per reply. Older replies exist in one language and have no switch.

### 2026-11-04 · What the agent defers carries the label "next"
Two of a user's wishes (#145, #146) got "kommt als Nächstes dran" (next in line) on 2 Nov and then
nothing for two days: the daily run takes up issues whose last comment isn't the agent's, and here
the agent's own promise was the last comment. Deferred messages now get the label "next", and the
daily run works on those too, oldest first. A label rather than recognising the reply's wording:
the wording changes with the language and the agent, the label doesn't.

### 2026-11-03 · Workflow scripts retry a dropped connection to GitHub
A deploy check failed because one GitHub API call in it was cut off ("other side closed"), so the
users weren't told their change was live and a health issue waited for a person. Every
`actions/github-script` step now retries failed calls up to 3 times (`retries: 3`). The price: when
a write did reach GitHub before the connection dropped, its retry can repeat it (a comment twice, a
merge reported as refused). That is rare and visible, while a failed run stops the pipeline until
someone looks.

### 2026-11-03 · An update never reloads the page under someone's hands
The owner (#215): a new version going live made the open app ask for a reload or reload itself,
losing work. The reload after a missing on-demand part (`src/lib/lazyload.ts`) now waits
(`reloadWhenSafe`) until the user changed page or left the tab, and nothing is being saved, imported
or typed; until then the page keeps working. The service worker still updates silently.

### 2026-11-02 · Node 26, and GitHub's machines pinned to Ubuntu 24.04
The weekly drift check (#136) warned that `ubuntu-latest` moves to Ubuntu 26 from 19 Oct 2026 and
that Node 22 reaches its end of life on 30 Apr 2027. The workflows' fallback to GitHub's machines
now names `ubuntu-24.04`, the image the setup and the home runner image are built on, so an image
change is a deliberate pull request rather than a surprise on a day the home runners are off. Node
moves to 26, the active LTS (until April 2029): the workflows, the home runner image, and Vercel's
builds and the combos function (`engines` in package.json, which overrides the project setting).

### 2026-11-02 · Questions: the database looks every minute
The owner asked to make answers to questions come faster. Before the assistant even started, a
question could wait for the database's next check (every 5 minutes) and, right after an earlier
answer, for the lane's 3 minutes between wake-ups: up to 8 minutes for a follow-up. agent_pump now
runs every minute (a few small queries; nothing happens when nothing waits) and the lane's wake-ups
are 1 minute apart. The 20 a day stay, so a burst of messages can't use more of the owner's Claude
plan. A question the assistant is answering right now is not woken a second time: two sessions
would answer the same thing, and the first answer would make the second session's key invalid.
The rest of the wait is the session starting (about a minute) and the assistant's own work. A
faster model or a separate scheduled task for questions would shorten that further; both are the
owner's call (his Claude plan, and a second token in the database vault).

### 2026-11-02 · The way to an answer is shown, problems with their reason
After sending a question the owner saw nothing for 1–2 minutes (the session starting) and, when the
session couldn't reach the database, nothing at all. He asked for the steps before the assistant
and for the error itself, so a user can retry or report it. The app shows what the database knows
(the wake-up and the routine's answer code) and what the session says went wrong; a session that
can't reach the database says it through the issue (an internal status comment and a workflow),
since GitHub is the one thing it can always reach. The codes are put in plain words (429: the Claude
allowance is used up) rather than hidden, and "Melden" (report) turns the problem into a bug report
the user can send as is.

### 2026-11-02 · Replies in the person's language
The first users were German, so replies were German; the owner, who reads little German and uses
the app in English, asked for answers in the language he writes in. The assistant now answers in
the language of the message (the newest one, so a conversation can switch), falling back to the
person's earlier messages and then to their app language for one-word messages. The fixed texts the
pipeline sends have no message to go by, so they follow the app language the report recorded
(`context.language`, also on the issue). Notes and reports for the owner stay English.

### 2026-11-02 · A question is never stranded by one failed session
The owner's first test question after the question lane went live got no answer: the scheduled
task's cloud environment allowed only its default hosts, so the session couldn't reach the
database, and the wake-up had already been used (`agent_pump` clears the flag when it wakes). The
person saw nothing, and nothing put the question back in line. Two safety nets now: the session
answers from the question's GitHub issue when the database is out of reach (always reachable, and a
plain answer beats silence; their game data waits in the database), and the database itself wakes a
question again when a wake-up led to no answer within 30 minutes (3 times in 6 hours at most, so a
lasting fault doesn't use up the lane's 20 daily rounds). Fixing the environment stays the owner's
(it's his account), so the session opens a health issue rather than retrying silently.

### 2026-11-02 · Free tiers now, the own stack later; tests on a home runner
GitHub's 2,000 free Actions minutes lasted one day of busy development, and the $10 budget the next.
The owner doesn't want less testing (every change runs the full suite before it merges) and wants
to stay free. So the jobs can run on a self-hosted runner, which GitHub
doesn't bill, switched by two repository variables so GitHub's machines remain the fallback.
Moving CI elsewhere was considered, but the issues, the feedback pipeline, the merge bot, Dependabot, the previews and the Claude
sessions all live on GitHub, so it would mean mirroring and reporting back for the same result.
The direction: the app is built to stay inside free tiers (GitHub, Vercel, Supabase), as an
exercise in running efficiently; once it is stable and runs by itself, the owner moves the whole
hosting to his self-hosted stack. Choices should keep that move easy: standard Postgres features
(migrations, no Supabase-only tricks where avoidable), the self-hostable sync server, plain
containers. The free tiers' limits are treated as the environment's constraints, like the ones the
own stack will have: the app and the agentic workflow have to run inside them by themselves, so the
move can expect the same performance. Before the move is planned, two weeks (2–16 Nov 2026, #199)
test whether users can drive the development with no or minimal involvement from the owner; the
weekly report measures it (`scripts/weekly-stats.mjs`: answer times, what he had to do himself, each
free tier's use) and the last one gives the verdict.

### 2026-11-02 · The owner decides in the app
The owner wants as little involvement as possible, but where he is needed, it should be quick:
what needs him arrives in his own Nachrichten ("👑 Für dich", next to everything else he uses),
and what he writes from his account counts as his decision, so a "yes" there is enough and nothing
waits for him to open GitHub. The weekly report goes there too, short and full of links. His
account is recognised by the database (the account with the owner's limits), not by a nickname,
which anyone could choose; the issue workflow labels his reports `owner` and the reply workflow
marks his answers, so the agent can tell.

### 2026-11-02 · A draft that travels: the bar (wish #159)
To report something that spans several pages, the owner chose a draft that becomes a small bar on
every page (📷 adds the page), over opening the 💬 window on each page (option A): one tap per page,
no window in the way, and the pictures are of the page itself, not of a window over it. The owner
asked for the same bar for answers in a conversation. One draft at a time is in the bar (it takes
the 💬 button's place); the others stay drafts where they were written. A report takes up to 5
pictures (its first screenshot plus 4), an answer 3, to keep rows and issues small.

### 2026-11-02 · Choices are shown, not described
The owner was asked to choose between two ways of collecting screenshots, each described in a
sentence, and couldn't picture either ("hard to visualize"). A flow is hard to imagine from text,
so the agent now shows each option: pictures of the real app with throwaway UI on top (dummy data,
nothing committed) or, for bigger things, sketches in the app's look; each also as a clickable
version (`scripts/storyboard.mjs`). The owner suggested Claude artifacts for this; they belong to
the owner's account and are private, so users couldn't open them. Instead the app shows the
clickable version itself, inside the reply, in a sandboxed frame (a sketch is one self-contained
HTML file kept like a picture: no new storage, no new service, nothing for users to sign into).
The sandbox allows scripts only, and the sketch may load nothing, so even a bad sketch can't reach
the app, its data or the internet. The other way round, users can add up to 3 pictures to an
answer, with their own marks: kept on the answer's row like the replies' pictures and put on the
issue the way a report's screenshot is, so describing something with a picture works in the middle
of a conversation too.

### 2026-11-02 · Devices online by a once-a-minute heartbeat, not a live channel
The owner wanted to see which devices are added and which are online, plus a small connection
status, "efficient and fast". A live presence channel (Supabase Realtime) is instant but needs a
private channel with its own access rules and a socket per open app; for a handful of friends a
heartbeat is enough: each open app writes one small row update a minute while in view, "online"
means seen in the last two minutes, the list refreshes every 30 s while open. The dot itself needs
no server at all: it reads the sync's state, the browser's online flag and the outbox.

### 2026-11-02 · Offline first also for messages and every screen
The owner: without internet, everything as it was must stay usable (messages, trash, …) and what
is written must go out later. Collection, decks and trash were already on the device; two gaps:
Nachrichten came only from the server, and the service worker cached a screen's code only once it
had been opened online, so a screen never opened failed offline. Now the inbox keeps a copy per
account on the device and an outbox for reports and answers written offline (sent oldest first when
online again), and the app has the service worker cache every file of its release at each start. The
list comes from the build, so the service worker file itself needn't change with each release.

### 2026-11-02 · Questions get a lane of their own, with live status and the person's data
The owner wants questions to feel like an AI chat grounded in the user's own cards, with fast
answers and visible progress, without more cost than needed. A question needs no code, tests or
deploy, so it shouldn't wait 15 minutes behind fixes: questions wake the same scheduled task on a
lane of their own (20 rounds a day, 3 minutes apart; one task and one API token, nothing new to set
up) and count against limits of their own. Grounding: a question can carry the person's game data
(a switch, on by default; game data only), which arrives with the issue, so no share request and no
extra round is needed; a small script queries it. Live status: the agent has no database access and
a GitHub comment per step would start a workflow each time (Actions minutes), so it calls narrow
functions directly with a per-question key from its wake-up: read that question, set one of five
steps, answer it. The answer goes straight into the conversation, not through an issue comment: a
comment starts the sync workflow (a minute) and a follow-up the reply workflow (another), so a
question cost 3 or more minutes and arrived 30 seconds late; now about 1 (making the issue, kept as
the record with the exchange as an internal note). The key changes with each answer, so a key in an
old wake-up can't post again. The game data never goes to GitHub (it lived on in issue comments,
outside the person's control) and is deleted from the database after 7 days (the owner agreed): a
question is answered in minutes, and a follow-up a week later can send fresh data. If the database is
out of reach, the conversation still shows "Der Assistent ist dran".

### 2026-11-02 · Roomier usual limits: 10 an hour, 30 a day, 40 answers
The owner asked whether a friend's limits (5 reports an hour, 10 a day, 20 answers) were roomy
enough. One keen evening would have put messages in the queue. The message limits don't
drive the cost: the assistant's wake-ups do, and they have their own cap (10 a day for everyone
together, batched, plus 5 urgent), as does the shared 50 a day. So the usual limits are now 10 an
hour, 30 a day and 40 answers (`feedback_limit()`, migration 20261102T0800), reached only in an
unusual burst; over them a message still waits for its turn.

### 2026-11-02 · The branch rules read SQL in one pass
A branch may apply only new things to the production database (`scripts/migrate-parse.mjs`). The
parser stripped quoted strings before comments, so an apostrophe in a comment ("the agent's
wake-up") opened a string that hid every statement up to the next quote: 20261102T0500 (queue over
the limits) replaced existing functions and triggers from its branch before review, and 0300 replaced
`feedback_stuck()` the same way. Both had been tested locally and merged unchanged, but 0500 was
changed after that first run and the change never ran (0600 then failed). Now comments, strings and
function bodies are read in one pass, left to right, with tests for this; the missing part of 0500 is
20261102T0550. An applied migration file is never edited: the next change is a new file.

### 2026-11-02 · Over the limits, messages wait instead of being refused
The owner: a user over the limits (5 reports an hour, 10 a day; 20 answers a day) was told to wait
and had to send again later. The limits are there to pace GitHub's minutes and the agent, not to turn
people away, so now the message is saved and gets the next free slot: the database works out when
(first come, first served, on the 5-minute grid its job runs on), the app and an automatic note in the
conversation say the time, and the job sends it then. A device with 30 waiting is still refused.
The owner tests and reports far more than anyone, so limits can differ per person (`feedback_limits`):
the owner's account gets 20 an hour. The database has no admin role, and the repository must not hold
an address or an account id, so the migration finds the account by its nickname and as the author of
one known conversation (both must match, so someone else named "owner" isn't picked).

### 2026-11-02 · A page never goes blank
The reply renderer in Nachrichten (Messages) is loaded on demand, from a file named after its
content. After a deploy the old file is gone, so a page opened before the update couldn't load it,
and with no error boundary React left the whole screen empty (reported by the owner, `/inbox/51`).
Now a part that can't be loaded is replaced by a plain stand-in and the page reloads once to the new
version (`src/lib/lazyload.ts`, Vite's `vite:preloadError` too), and any page that fails to render
says so with "Neu laden" (reload) instead of going blank (`src/components/PageGuard.tsx`).

### 2026-11-02 · No bug fix merges without showing the user the result
The owner: replies to bug reports said "✅ live" without the before/after pictures that were agreed
(conversations 52 and 53). The pictures were only in the agent's instructions, and in a hurry it left
them out. Now the merge bot holds a fix that changes the app until the reply on the user's issue has
a picture of the fixed app, and their own screenshot next to it when they sent one; it wakes the
agent for it. Fixes outside the app (database, workflows) and wishes (they have their preview) don't
need it, and a held fix doesn't hold up the other pull requests.

### 2026-11-02 · Limits that don't depend on the agent's good behaviour
Three things relied only on the agent following its instructions: test reports were recognised by
words anywhere in a message (a real "bitte ignorieren" silenced it), messages we start could reach
any inbox in any number, and main would deploy a commit that skipped the tests. Now test reports must
start with the live checks' own marker and a time stamp, the database caps proposals (1 per person,
2 in all per 13 days) and forwarded chats (10 a day), and deploy.yml builds only merged pull requests
and the automation's own commits.

### 2026-11-02 · Lost messages are sent again by the database
A report, an answer or a wake-up is one HTTP request from the database. GitHub answers a workflow
dispatch with 204 even when Actions can't run it (out of minutes, as on 1 Nov), so a successful request
doesn't mean an issue came of it. The database therefore judges by the result: no issue, no delivered
mark, a refused wake-up, and sends again with growing gaps for about 16 hours. The workflows look for
an earlier result first, so a retry never makes a second issue or comment. The daily health check
fails while something is stuck, which tells the owner.
### 2026-11-02 · Tests: everything on the phone, the desktop size for what differs
The owner asked to keep Actions costs near zero. Every test ran at phone and desktop size, and most
users are on phones; many tests already ran once ("once is enough"), mostly on desktop. Now every test
runs at phone size, and the desktop size runs only the layout at wide widths, the feedback view and
the main flows (collection, search, decks, review). 3 test machines instead of 5: each job is billed in
whole minutes plus its setup, so fewer, fuller machines cost less (about 15 billed minutes a run
instead of 21) at about the same wall time. The deploy safety net runs every six hours instead of three.

### 2026-11-02 · Branches add, they don't change
Branch migrations run against the production database before review, and until now everything
not deleting data counted as "additive": a wish branch could give an existing function a new body
(the secret check, the rate limits, the agent's wake-up), add an access rule to an existing table, or
schedule a job, before its tests or the user's "passt", and an abandoned branch stayed applied. Now
a branch applies only new things; changes to what exists wait for main. The cost: such changes can't
be tried live on a branch any more. To go back, make `branchHold` in `scripts/migrate-parse.mjs`
return '' for `replaces`.
### 2026-11-02 · Tests only for changes that are ready to merge
On 2 Nov the Actions budget ran out again and stopped the whole pipeline: November had used about
3,740 minutes (2,000 are free), 85% of them browser tests (about 17 minutes a run, on every push).
Many runs were for branches that couldn't merge yet: wishes waiting for "passt" get pushed several
times while the user tries them, and their test results mattered to no one until then. Now the tests
run only once a pull request has `automerge` (the merge bot starts them; until then every job is
skipped, which costs nothing and counts as not tested), and the merge bot no longer starts for other
labels or skipped runs. The agent still tests its area locally before pushing. The cost: a red test
shows up only when the change is about to merge, a few minutes later than before.

### 2026-11-02 · The merge queue retests one branch at a time
After each merge the bot used to bring every waiting branch up to date and retest it, but only one can
merge next and the rest are behind again right after: with 7 waiting, about 28 test runs (~400 Actions
minutes) where 7 do, and runs queued for free runners. Now only the next in line is updated; the
others wait. It isn't slower, since merges happen one at a time anyway. And a branch behind main only
by files the tests don't cover (docs, migrations, other workflows) merges on its green run: the
tested app and tests are exactly what lands.
### 2026-11-01 · The app keeps up with the world by itself
To need almost no maintenance, drift is found and handed over instead of waiting for someone to
notice: a weekly drift check tests the outside services against the fields the app reads, collects
deprecation warnings, Node.js end of life and security problems into one issue for the agent, and
Dependabot's major updates go to the agent too (it reads the release notes, adapts and tests). The
owner delegated these; only updates that need a product decision come back to the owner.

### 2026-11-01 · Fewer GitHub Actions runs
A busy day (about 15 pull requests at once) used up the month's 2,000 free Actions minutes and stopped
everything, the feedback pipeline included. Tests now run only on pull requests (not again on main,
which only gets tested commits), outdated runs are cancelled, and the merge bot starts only on labels
and finished test runs.

### 2026-11-01 · Repairs skip the queue
A pull request that was already approved (conflict, red tests, a broken deploy) waited for one of the
10 daily rounds; on a busy day that meant hours. The owner chose to let these wake the agent at once,
with their own cap of 5 a day, at the cost of a little more of the Claude allowance.

### 2026-11-01 · Vercel builds only wish branches by itself; main through a deploy hook
On a busy day (about 15 pull requests, each push building a preview), Vercel's free plan stopped
building ("rate limited, retry in 24 hours"), and the deploy check took that for a broken deploy and
reverted a good change. Now only `main` and `wish-*` (previews for users) are built, the deploy check
recognises the limit (no revert), and the next green check tells every user whose change went live in
the meantime. Then main itself stopped building on every commit: `deploy.yml` asks Vercel through a
deploy hook, bundles merges that come in while it runs, skips changes that don't touch the app and keeps
a budget of 80 builds a day, so busy days don't slow down merging and never hit the limit.

### 2026-11-01 · A refused change is parked, not dropped and not retried on every start
A change the server refuses for good (e.g. a deck note over 32 KB) used to be sent again on every
page load. Dropping it from the outbox would lose it without a word; retrying forever is traffic that
can't succeed. Parked, it stays on the device, the person is told once and Settings lists it; a newer
version (they shortened it) goes up at once, and the same version is tried again once a day in case
the server changed. The account limit isn't parked across restarts: deleting other cards makes room.

### 2026-11-01 · Questions answered by the same agent, not a live chat
Users can ask about their page, cards, rules, prices and play, and get answers grounded in their
data and the web. A live chat would need the Claude API, paid per message, plus a server holding the
key and limits per user: that's a money decision for the owner. The asynchronous answer reuses
everything that exists (issue, inbox, notifications, the agent's tools and web search) at no extra
cost; answers take minutes instead of seconds.

### 2026-11-01 · Ideas round every two weeks, shaped with the users
Recurring questions show what the app should do by itself. Every two weeks an agent reads the recent
conversations and proposes at most two ideas to the people they came from (a sketch, choices to tap),
and only builds what they want. Big ones go to the owner first. Proposals are offers, never pushed.

### 2026-11-01 · Agent prompts point to files in the repo
The scheduled tasks' prompts only say "read docs/agents/<agent>.md and follow it". Only the owner can
edit a task's prompt; with the instructions in the repo, a change ships with its pull request instead
of waiting for someone to paste it.

### 2026-11-01 · English inside, German for users
The owner reads little German; the users are German. Everything developers and agents read (code,
issues, labels, internal notes, reports, docs, the agent's wake-up text) is English; the app, replies
to users and notifications are German. Issue titles and labels were German at first (`Fehler:`,
`dringend`, `konflikt`, `[[teilen:…]]`); they were switched, and the app and workflows still accept
the old marks in older replies. (Since 2 Nov 2026 replies follow the person's language: see
"Replies in the person's language".)

### 2026-11-01 · Tasks live in GitHub issues, not in files
Known bugs, ideas and things to verify were collected in `docs/open-issues.md`, mixed with process
notes and system docs. Now: tasks are issues with labels (`backlog`, `idea`, `verify`, `agent`,
`surprise`); docs only describe how things work.

### 2026-11-01 · Every change through a pull request, merged by our own bot
GitHub's auto-merge and branch protection need a paid plan for private repositories. Our merge bot
(`.github/scripts/automerge.cjs`) does the same: merge when up to date and green, one at a time,
update branches, send conflicts and red tests to the agent. Pushing straight to main deployed before
the tests had finished.

### 2026-11-01 · The deploy check reverts only what it can blame
A first version reverted healthy changes twice: once for its own missing permission, once because
its test didn't expect the "Neu in ManaLedger" (what's new) dialog. (A third healthy change was
reverted the same evening for Vercel's build limit; see "Vercel builds only wish branches" above.) Now it reverts only when the live app is shown
broken (after one retry) and the previous check was green; problems of the check itself only open
an issue.

### 2026-11-01 · Tests on 5 machines in parallel (3 since 2 Nov)
The suite took 18.6 min on one machine, close to the 20-minute job limit, because the tests share
servers and run one after another. Split across 5 machines (each with its own servers), with one
build and cached browsers: ~5 min, and fewer Actions minutes than before. No test was dropped.

### 2026-11-01 · Database changes applied automatically, with checks and automatic undo
Tokens handed over in chat for every change were slow and risky. Now migrations run from GitHub
(`SUPABASE_DB_URL`): transaction with own checks, copies of touched tables for destructive changes,
a health check against the live database and app, `@down` at once if anything is off, a dump before.
On branches only additive changes, so previews work without risk.

### 2026-11-01 · The inbox in the app instead of a Telegram bot
Users already write from the app; a second platform would need its own account, hosting and a
bridge. Replies are GitHub issue comments shown in the app (Nachrichten), with phone notifications.
GitHub comments can't start the agent, so answers go through the database, which wakes it.

### 2026-11-01 · Nicknames instead of e-mail; snapshots instead of database access
E-mail stays only for sign-in and password reset. The agent never gets database access: it sees the
page a report was sent from, and more only when the user taps "Ja, teilen". No public links to
screenshots; everything to the agent through the private repo, deleted after 30 days.

### 2026-11-01 · 🤖 / 👤 on every reply; "KI-Assistent" rather than "KI-Agent"
Users should always know whether the AI or a human answered. "KI-Assistent" is the everyday word
for German users; "Agent" sounds like jargon.

### 2026-11-01 · Limits: 10 rounds a day, urgent outside them
The agent runs on the owner's Claude plan. 10 quick rounds in 24 hours, 15 minutes apart (messages
in between handled together), plus the morning round. Urgent bug reports (something important
doesn't work at all) go at once and don't count, with their own cap of 5 a day.

### 2026-11-01 · Self-hosting: no
Vercel and Supabase do servers, updates, backups and uptime for free at this size. Self-hosting
would move that work to the owner. Reconsider when free limits or terms stop fitting.
(Partly superseded on 2 Nov: the tests can run on a self-hosted runner, see "Free tiers now, the
own stack later".)
