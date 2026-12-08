# Operations: the automation, secrets, and what to do when something is red

Everything runs by itself; problems open an issue labelled `health` (GitHub notifies the owner) or go
to the feedback agent. This page lists what runs, how it decides, and the few things a human may
have to do.

## From a pull request to the live app

| Step | What it does | Time |
|---|---|---|
| **Tests** (`ci.yml`) | On pull requests labelled `automerge` (ready to merge), started by the merge bot when the label comes, and by hand; pushes to a branch without it (a wish waiting for "passt") skip every job, which costs nothing; not again on main after a merge, since the merge bot only merges branches that are up to date and green; a newer commit on a branch cancels the older run. `changes`: docs-only changes (docs, `*.md`, the logo, `e2e-live/`, `supabase/`) skip the browser tests. `check`: type check, lint, the merge bot's offline test, one build of the app for the tests. `e2e`: the Playwright suite on 3 machines at once, each with its own test servers (on one machine the tests share servers and run one after another); browsers cached. Every test runs at phone size; the desktop size runs the layout at wide widths and the main flows (`playwright.config.ts`). | ~7 min (median of green runs, Nov–Dec 2026; docs: seconds) |
| **Merge bot** (`automerge.yml`, rules in `.github/scripts/automerge.cjs`) | Pull requests labelled `automerge` merge (squash) once up to date with main and their tests for exactly that commit are green, one at a time. A branch behind main is updated and retested, one at a time (the lowest number not waiting for a fix; the others wait their turn, since after each merge they would be behind again). A branch behind only by files the tests don't cover (docs, Markdown, `supabase/`, `e2e-live/`, workflows other than `ci.yml`) keeps its green run and merges without a retest, which also spares it `needs-update` after workflow changes. A conflict → `conflict`, red tests → `tests-failing`, a branch the bot may not update (main changed workflow files, which the workflow token can't write) → `needs-update`: an internal comment on the linked feedback issue (PR body "Feedback: #n" or branch `fix-<n>` / `wish-<n>`) wakes the agent at once (`agent_wake`: a repair, outside the 10 daily rounds, at most 5 a day), otherwise a health issue. A fix for a user's bug report (linked issue labelled `bug`) that changes the app (`src/`) waits with `needs-pictures` until a reply to the user on that issue (`<!-- ai -->`) shows the result: a picture of the fixed app (`[[image:…]]`, from `scripts/feedback-attach.mjs`), plus `[[image:before]]` when the report came with a screenshot; the agent is woken like for a conflict, and a reply with a picture starts the bot again. A wish or proposal a player asked for (linked issue labelled `wish` or `proposal`, not `owner`) needs their answer to the preview: a message from them in the app, written after the pull request was opened, as the database has it (the `<!-- app-message N -->` comment only points to it: `agent_app_answer` returns its issue, text, time and whether the owner wrote it; a comment alone can be made by anyone who can start `feedback-reply.yml`, [red-team.md](red-team.md)); without one the bot takes `automerge` off again, labels it `needs-ok` and wakes the agent, which adds `automerge` again after their yes (the bot can't tell what the message says). A pull request that changes the guardrails (`.github/`, `CLAUDE.md`, `docs/agents/`, the Playwright configs, `e2e/helpers.ts`, `e2e/build.mjs`, `e2e/env.mjs`, `tsconfig*.json`, `.oxlintrc.json`, `scripts/migrate*.mjs`, `supabase/migrations/README.md`, also renamed from there), adds a migration that changes access to a table it doesn't create (policies, table grants, row level security off) or deletes or rewrites existing data (statements of the migration itself, not function bodies), deletes a test file, removes more test or check lines (`test(`, `expect(`, `assert(`) than it adds across its test files, or adds `.skip`/`.only`/`.fixme`, waits for the owner (Dependabot's updates excepted): `automerge` comes off, `needs-owner`, and an issue labelled `owner` ("Decision: pull request #n changes the guardrails", sent to his app through `feedback-propose.yml`) asks him. His answer there, as the database has it (from his account, on that issue, written after the branch's newest commit, saying yes without a no), lets it merge once the agent adds `automerge` again; the bot then closes that issue. Dependabot updates without a major version jump get `automerge` by themselves; major ones get `agent` (the feedback agent adapts the code, then labels them `automerge`), and so does one whose tests are red (it needs code changes). A refused merge is retried on the next run. After a merge it closes the issues the PR body names with "Closes #n" (also "Closes #1, #2 and #3") (GitHub doesn't reliably do it for merges by the workflow token); feedback issues are left to the deploy check. Runs held back for approval or cancelled don't count as red, and don't keep it waiting: one green run of the commit is enough. | seconds after green |
| **Database changes** (`migrate.yml`, `scripts/migrate.mjs`) | Applies new files in `supabase/migrations/`: on branches only new things (nothing that changes what exists, see the rules), on main all. Dump first (kept 14 days), each change in one transaction with its own `@verify`, then a health check (tables, row counts, row level security, access rules, functions, app and API answering); anything off → its `@down` runs at once. [Rules](../supabase/migrations/README.md). | ~1 min |
| **Deploy check** (`deploy-check.yml`, `e2e-live/smoke.prod.spec.ts`) | Started by `deploy.yml`. Waits for Vercel, then the live app must show the new version (or a newer commit of main, which contains it) and open its main pages without errors (one retry). Green: the linked feedback issue gets "✅ ist jetzt live" in the app and is closed (unless another open pull request names the same issue, e.g. a wish on a preview waiting for "passt": then the conversation stays open and is not marked "Taken care of"), as do earlier merged changes whose own check couldn't run (`.github/scripts/live-catchup.cjs`). Red: the change is reverted on main at once, but only if the last check that really tested the live app was green (otherwise the check itself may be the problem; checks stopped by Vercel's limit tested nothing and don't count); the revert is checked the same way; the agent is woken, reverted or not; a health issue. When main has moved on while a check waits, the check still runs (so the user hears it is live) but never reverts: the newer commit's own check decides; a red one still opens a health issue and wakes the agent, since a newer check may never come. On green it moves the tag `live` first, then tells the users (one failed message doesn't stop the others). A problem of the check itself (e.g. Vercel status unreadable) only opens a health issue. Vercel's daily deploy limit (it says "rate limited"): nothing reverted, one health issue, and `deploy.yml` tries again every six hours. | ~1–2 min |
| **Deploy** (`deploy.yml`, `vercel.json`) | Vercel's free plan allows 100 deployments a day, so Vercel builds nothing by itself except `wish-*` branches (the previews users try before "passt"). After each merge the merge bot starts `deploy.yml`: if main has app changes since the tag `live` (anything outside docs, workflows, tests and database migrations), it asks Vercel to build main through the deploy hook (secret `VERCEL_DEPLOY_HOOK`) and starts the deploy check. Requests that pile up collapse into one, which deploys the newest main. At most 80 builds in 24 hours from here; above that, and as a safety net, it runs every six hours. The weekly rebuild forces a build. It builds only what came through the merge bot: GitHub's record of who updated main since `live` is checked (`.github/scripts/main-guard.cjs`, offline test in CI). An update by anyone else (a merge by hand or through the API, a push: the committer name can't tell, as whoever pushes sets it) opens "Alert: main changed outside the merge bot" (labels `owner`, `health`) in the owner's app; if it changed the app, nothing is built until he deploys with force = yes (a forced deploy is checked and reported too; force only skips the hold). It guards the build only: a migration is applied and a changed workflow is in effect as soon as it is on main. Updates that touch only docs, workflows and the like are reported and built with the rest, so an edit on github.com doesn't hold back the next fix. A merged fix for a user that changed nothing in the app (a migration, a workflow) isn't built, but the deploy check still checks the live version, which tells the user. | ~1 min + Vercel's build |

The workflow token can't start workflows by itself (GitHub's rule), so the merge bot starts the
tests after updating a branch, those test runs wake the merge bot when done, and after a merge it
starts the database changes and the deploy check itself.

**GitHub Actions minutes** (free plan, private repo: 2,000 a month): a pull request with code costs
about 15 minutes (3 test machines, each rounded up to whole minutes, plus the checks), docs-only about 1, a deploy check about 2.

## Feedback pipeline

See [feedback-loop.md](feedback-loop.md). Workflows: `feedback-issue.yml`, `feedback-sync.yml`,
`feedback-reply.yml`, `feedback-share.yml`, `feedback-status.yml` (a session's error into the conversation), `feedback-propose.yml` (proposals and forwarded chat messages into the inbox),
`feedback-resync.yml` (repair). Two scheduled tasks (claude.ai/code/routines):

- **"ManaLedger Feedback-Agent"**: daily at 8:37 Berlin time plus an API trigger the database calls
  (`agent_pump()`, every minute and when an issue is linked). Instructions:
  [agents/feedback-agent.md](agents/feedback-agent.md).
- **"ManaLedger ideas round"**: on the 1st and 15th of each month at 10:42 Berlin time. Instructions:
  [agents/ideas-agent.md](agents/ideas-agent.md).

Both prompts only point to their file, so changing the instructions is a pull request. (Before
2 Nov 2026 the feedback agent's prompt held the whole text; the owner pastes the short prompt from
its file once.)

The tasks' cloud environment must reach the app's own hosts: its Network access is "Custom", with
the default list of package managers and these allowed domains: `your-project.supabase.co`
(the question lane reads and answers questions there) and `your-app.vercel.app` (checking the live
app). GitHub is allowed by default. With the default "Trusted" setting the question lane can't work:
it then answers from the question's issue and opens a health issue (agents/question-agent.md).

### Live checks of a branch

Some flows only work against the real database and GitHub (the inbox, questions, proposals). They
run with a test account (`e2e-live/private/test-account.env`: `LIVE_EMAIL`, `LIVE_PASSWORD`; private,
never committed) against a local build of the branch:

```sh
VITE_SUPABASE_URL=https://your-project.supabase.co VITE_SUPABASE_ANON_KEY=<publishable key> \
  npx vite build --outDir /tmp/live-dist && npx vite preview --port 4175 --outDir /tmp/live-dist &
LIVE_BASE=http://localhost:4175 CHROMIUM_PATH=/opt/pw-browsers/chromium \
  npx playwright test -c playwright.prod.config.ts e2e-live/inbox.prod.spec.ts e2e-live/questions.prod.spec.ts
```

The publishable key is public (it is in the live app's code; Vercel → Environment Variables). Each
run writes test issues starting with "Live-Test" and a time stamp (and "bitte ignorieren", please
ignore), which never wake the agent and are closed at the end. Database changes of the branch must be applied for these to pass; a branch applies only new things, so a change to an existing function is checked live after the merge.

## Nightly and weekly

GitHub starts scheduled runs late on its free plan, often by hours: the 07:23 health check ran
between 13:19 and 14:26 UTC in late October 2026. The times below are when they are asked for; what
needs to happen at an exact time (the nightly backup, the price collection, the agent's wake-ups)
is started by the database's own scheduler (pg_cron) instead.

| What | When | On failure |
|---|---|---|
| Backup: snapshot inside the database (3 days) + gzipped JSON on the `backups` branch (30 days), read straight from the database (`backup.yml`) | nightly 02:13 UTC | health issue when the newest copy is older than 2 days |
| Price history (database, Scryfall) | nightly 03:05–05:00 UTC | health issue if the last complete run is older than a day |
| Health check: site, card-name lists, OCR files, sign-in, Scryfall; wakes the database; no message from a user stuck (`feedback_stuck()`); nobody waiting more than 12 hours for an answer (the agent may have stopped: Claude's limit, the scheduled task, its token; then the owner also gets an issue labelled `owner`, "Alert: the feedback agent isn't answering", in his app, sent through `feedback-propose.yml`, which closes by itself once nobody waits); the database's scheduled jobs (`agent_pump`, `feedback_retry`, prices, backup) without failures in the last 24 hours (`cron_health()`: runs, failures and the last error per job, e-mail addresses removed); main's app changes live (not still pending after main has been quiet for 13 hours: deploy hook, Vercel or the deploy check stopped); starts the merge bot if pull requests are waiting (in case a wake-up got lost) | twice a day, 07:23 and 19:23 UTC (`maintenance.yml`) | its own health issue ("health check failed"), closed when green again; other health issues are closed by whatever opened them |
| Feedback-token expiry reminder (`.github/feedback-token-expires.txt`) | daily from 14 days before | issue labelled `token` with steps |
| Rebuild for new sets' German names | Mondays | — |
| Drift check (`drift.yml`): outside services against the fields the app reads (`e2e-live/apis.prod.spec.ts`: Scryfall, EDHREC, Commander Spellbook, exchange rate, MTGJSON), deprecation warnings in recent runs, Node.js end of life, `npm audit`, major versions, versions pinned inside workflow steps, whether the database API still takes the workflows' key | Wednesdays | one issue "Drift check" (`health` + `agent`) that the feedback agent works through; closed when clean |
| Feedback cleanup: screenshots and page data after 30 days | daily (pg_cron) | — |
| Weekly report from the agent | Mondays | issue "Weekly report <date>" (`report`, `owner`): also in the owner's Nachrichten ("📊 Für dich", `feedback-propose.yml`) |

## GitHub Actions minutes

The repository is private, so GitHub Actions has 2,000 free minutes a month; beyond that only with a
budget (github.com/settings/billing). A test run costs about 15 minutes (3 machines), every other run at
least 1. To stay inside: tests only on pull requests that are ready to merge (`automerge`), outdated
runs cancelled, the merge bot started only by the `automerge` label and test runs that ran, and only
one waiting branch retested at a time. In November 2026 the tests were 85% of the minutes: about 17
a run (each of the 5 jobs is rounded up to whole minutes), on every push, also to wishes still being
tried. Feedback: a
bug report or wish costs a minute for its issue and one per reply and follow-up; a question about 1 in
all (answers and follow-ups stay in the database, a phone notification only when the person is away),
and internal notes start no workflow. On 1 Nov 2026 the minutes ran out after about 850 runs in one
day; then nothing runs (tests, merges, deploy checks, the feedback pipeline) until the budget is raised
or the month turns. Messages from users stay in the database: reports and answers are sent again
by themselves for about 16 hours (`feedback_retry()`), and our replies are brought back to the app with
"Feedback resync". On 2 Nov the $10 budget was used up as well (3,690 minutes in two days).

Every job can run on the owner's self-hosted runner instead, which GitHub doesn't bill: the
repository variables `CI_RUNNER` (the tests) and `JOBS_RUNNER` (everything else) set to `manaledger`
send them there; unset, they run on GitHub's machines.

## Vercel deployment storage

Vercel's free (Hobby) plan keeps up to 10 GB of deployments: every deployment of the last 30 days
counts, older ones are trimmed to the 3 newest production and 3 newest of any kind; above 10 GB,
older deployments are deleted at once and new ones can be refused. A deployment of ManaLedger is about
21 MB, most of it the scanner's OCR files (`scripts/copy-ocr.mjs` copies only the engine variants
the worker loads). Previews are built only for `wish-*` branches, production at most 80 times a
day (`deploy.yml`). In the project's settings the Deployment Retention Policy keeps preview,
canceled and errored deployments as briefly as possible. On 2 Nov 2026 Vercel warned at 75%.

## Secrets (names only)

| Where | Name | For |
|---|---|---|
| GitHub Actions | `SUPABASE_DB_URL` | database changes, backups (session pooler connection string) |
| GitHub Actions | `SUPABASE_ANON_KEY` | workflows calling the database's API (public key) |
| GitHub Actions | `FEEDBACK_AGENT_SECRET` | workflows ↔ database (same value as the vault's `feedback_agent_secret`) |
| Supabase vault | `github_feedback_token` | the database starting GitHub workflows (expires: see reminder) |
| Supabase vault | `feedback_agent_secret` | see above |
| Supabase vault | `routine_fire_url`, `routine_fire_token` | waking the feedback agent (its API trigger) |
| GitHub Actions | `VERCEL_DEPLOY_HOOK` | asking Vercel to build main (`deploy.yml`, the deploy check's revert); Vercel → Settings → Git → Deploy Hooks |
| GitHub Actions | `VERCEL_DEMO_DEPLOY_HOOK` | asking Vercel to build the demo edition ([demo.md](demo.md)); optional |
| Supabase vault | `vapid_public_key`, `vapid_private_key` | phone notifications (created once by `migrate.yml`) |
| Vercel | `VITE_SUPABASE_URL`, `VITE_SUPABASE_ANON_KEY` | the app (tick "Preview" too, for test links) |

## When something is red

- **A pull request has `tests-failing` / `conflict` / `needs-update`:** the agent gets it if it's linked to a feedback
  issue; otherwise merge main into the branch, fix, push; the label goes once green.
- **Deploy check reverted a change:** the health issue links the run. Fix the cause in a new pull
  request. If the revert itself failed: Vercel → Deployments → the previous one → *Instant Rollback*.
  Database changes are not undone by a revert (they're additive first, so the old app still fits).
- **Database change failed:** the run's summary says what and whether it was undone. Undo one by hand:
  Actions → "Database changes" → Run workflow → version. Worse: the run's dump (`pg_restore`), or the
  nightly backups (`scripts/restore-backup.mjs`).
- **Replies don't show in the app:** Actions → "Feedback resync" → Run workflow.
- **The agent doesn't answer:** the task's run history at claude.ai/code/routines; Nachrichten shows
  when the last wake-up was refused (Claude allowance used up); the vault needs `routine_fire_url` and
  `routine_fire_token` (a new token: Edit the task → API → Regenerate, then update the vault). A
  health issue "Question lane can't reach the database": the environment's allowed domains (above).
  A question whose wake-up led to no answer is woken again after 30 minutes, at most 3 times in 6
  hours; after that, a follow-up in the app ("nochmal", again) wakes it.
- **No phone notifications:** the user switches them on in Nachrichten; the run log of "Feedback reply to app" shows "sent" / "device(s)".
- **Backup failed:** the run log of "Backup"; it needs `SUPABASE_DB_URL`.
