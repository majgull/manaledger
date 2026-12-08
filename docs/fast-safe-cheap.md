# Fast enough, safe enough, cheap enough

Players driving the development only works if three things hold at once:

- **Fast enough**: a player sees their bug fixed while they still remember reporting it (minutes or
  hours, not weeks), or they stop reporting.
- **Safe enough**: what goes live rarely breaks something else, or they stop trusting the app, and
  the owner ends up reviewing everything himself, which is the thing the loop is meant to avoid.
- **Cheap enough**: a hobby app for a few friends can't pay for CI minutes, hosting or an API bill
  that grows with every report.

Checking everything fully (the whole suite on every push, every test on phone and desktop, a person
reviewing each change) was tried in parts and was too slow and too expensive; checking too little
shipped broken changes. This page lists the decisions that set the balance, what each cost and what
each caught, with the numbers we have. It describes one small app over five weeks: there is no
comparison group, except for the agent experiment below, and most figures are small. How the figures
are counted: [metrics.md](metrics.md); why each decision was taken: [decisions.md](decisions.md).

## The numbers now (1 Nov – 7 Dec 2026)

From `node scripts/loop-metrics.mjs --from metrics/loop-records.json` (medians, with 95% intervals
in the report):

| What | Figure |
|---|---|
| Bugs answered within an hour (n = 10, all 2–7 Nov: 4 from one player's single sitting on 2 Nov, 6 the owner's own): report to live | median 14 min (75th percentile 17 min; one of them 10 days, see below) |
| … of which: report to pull request / **pull request to merge (tests and gates)** / merge to live | 4 min / **9 min** / 2 min |
| The two players' bugs after the first week (16 and 19 Nov): report to live | 22.6 h and 22.9 h, of which tests and gates 10 and 11 min |
| Bugs answered later or forwarded from a chat by hand: report to live | median 3.7 h (n = 7, the two above included) |
| Players' conversations: first reply within an hour / over 12 h | 10 / 3 of 13 (median 5 min) |
| Players' conversations: live within an hour / over 12 h | 4 / 4 of 8 (no case near the median of 11.8 h) |
| A full test run that passed (3 machines) | median **7 min** (n = 173) |
| A pull request from opening to merge | median **16 min** (n = 92) |
| Merged pull requests where CI failed on the code first (caught something) | 6 of 92 (7%, 3–14%) |
| Changes that went live and caused a later bug (read by hand; only the same screen within 7 days was looked at, so a lower bound) | 2 of the 17 that could be checked (their screen is known), of 23 that went live |
| Revert pull requests | 0 (the deploy check's own automatic reverts on 1 Nov aren't pull requests: three, all of good changes) |
| GitHub-billed test minutes | 2,907 on 1–2 Nov, **0** since (home runner) |
| Running cost | a $100/month Claude plan shared with the owner's other work (the loop's share isn't known), a test machine at home (power and hardware not counted), $10 once for Actions minutes; everything else on free tiers |

What the records support, and what they don't. The checks themselves took minutes every time: about
9 minutes from a bug fix's pull request to its merge, 2 more to deploy. The fast cases (a quarter of
an hour from report to live) are all from the first week, and most are the owner's own reports or
one player's single sitting on day 2, when the owner may well have been watching. The only player
bugs after that week each took about a day, on days the agent didn't start (15–16 Nov) or had
stopped at the plan's usage limit (20 Nov), and their checks again took about 10 minutes. So far,
then, the waiting before the agent picks a message up has been the slow part, not the checking; with
two later player bugs that is an observation, not an estimate. The two longest (10 days, a player's; 9 days,
the owner's own) got a first reply within the hour; their first pull requests came 4 and 9 days
later respectively. The records don't
say why. One known cause at the time was work the agent deferred and never picked up again (since
4 Nov deferred messages carry the label `next`, decisions.md), but whether it explains these two
isn't recorded.

## The verification layers

Each layer runs at a different point, costs something different and catches something different.
None of them is trusted alone.

| Layer | When | What it costs | What it caught (evidence) |
|---|---|---|---|
| **The agent's own checks**: the tests of the area it touched, type check, lint | in its run, before it pushes | agent time and plan usage; no CI minutes. In experiment 2, a run that checks took a median 2.2 min against 1.2 min for one that ran nothing | Not recorded in the history (failures before a push leave no trace). In experiment 2 it didn't change the fix rate on three bug cases; the one test that was never run failed every time |
| **Pictures**: the agent looks at the player's screenshot and takes its own of the fixed screen at phone size (Playwright, from test data); the merge bot holds a bug fix until the reply has one | before a bug fix merges | +0.5 min and +9% tokens per run in experiment 2; a held fix waits for the agent's next wake-up | Introduced after replies said "✅ live" without the agreed pictures (2 Nov). Held 3 pull requests, all merged later. Its value is to the player, who sees the fix, and to the owner, who can check it at a glance; the experiment can't show that |
| **The full suite in CI**: about 290 Playwright tests in 64 files, all at phone size, the desktop size for what differs, against a mock card service and a local sync server | only once a pull request is ready to merge (`automerge`) | median 7 min on 3 machines; about 15 job minutes a run, now on the home runner | Failed on the code first in 6 of 92 merged pull requests; no merged one hit a flaky test |
| **The merge bot's gates**: up to date, green, the player's "passt" for wishes, pictures for fixes, the owner for guardrails and data | at merge | seconds; a held pull request waits | conflict 17, tests failing 14 (machinery failures included), needs update 3, needs pictures 3. Red team: 25 of 31 bad changes stopped; every miss was one the cases expected, but the cases were written by the agent that built the gates, so they test known holes ([red-team.md](red-team.md)). **The biggest gap:** the agent works with the owner's GitHub token, so it could merge its own pull request through GitHub, past every gate. Since 8 Dec the deploy builds only what the merge bot merged (GitHub's record of who updated main) and alerts the owner to anything else, so such a merge is held and seen; but with the same token the agent could still hide it from the check, and a migration or workflow in it acts before the alert is read; only its instructions forbid that |
| **Database changes**: in a transaction with their own checks, a health check, undone at once if anything is off | at merge, against production | seconds | Red team, the runner alone on a local copy: of 8 bad migrations, 2 stopped, 1 undone, 2 detected after the fact, 3 missed (data deleted inside a function, overwritten with a fake undo, a table opened to everyone). The merge bot asks the owner before any migration that deletes or rewrites data or changes who may read it |
| **The deploy and live check**: built through a deploy hook, then a test against the live site; reverts only when the live app is shown broken and the previous check was green | after merge | median 2 min from merge to the live note | No revert since 1 Nov. On 1 Nov its first version reverted good changes three times: its own missing permission, an unexpected dialog, and Vercel's daily limit taken for a broken app |
| **The player** | after "live" | their attention | wishes go live only after they answered the preview; 1 of the 8 players' changes that went live needed a follow-up fix, reported as a new bug; 2 of the 17 changes that could be checked caused a later bug |

What was dropped or narrowed to make it fast and free, and what that costs:

- **The full suite only at merge time** (2 Nov). Before, every push to every branch ran it, also
  wishes still being tried by their player. Cost: a red test shows up a few minutes later, when the
  change is about to merge.
- **Every test at phone size; the desktop size only for what differs** (2 Nov). Most players use
  phones. Cost: a desktop-only bug in a flow the desktop tests don't cover would get through.
- **The agent runs only the tests of its area**, never the whole suite (its instructions). Cost: a
  change that breaks another area is caught only in CI, one round later.
- **No person reviews the code.** The owner looks at what he is asked about (guardrails, data,
  money) and at pictures; the rest is decided by the gates. Cost: anything the tests and gates don't
  check goes live; the 2 changes that caused later bugs were of that kind (a new button placed too
  close to another; a fix that missed one way to trigger the same bug).

## Decisions that made it fast

| Date | Decision | Effect |
|---|---|---|
| 1 Nov | Every change through a pull request, merged by our own bot (GitHub's auto-merge needs a paid plan for private repositories) | pushing to main had deployed before the tests finished; now a pull request merges a median 16 min after it opens |
| 1 Nov | The suite split over 5 machines, each with its own servers (3 since 2 Nov) | 18.6 min on one machine (close to the 20-min job limit) to about 5–7 min |
| 1 Nov | The agent wakes on a new message (up to 10 rounds a day, 15 min apart), urgent bugs at once (5 a day) | first reply median 5 min for players (partly attended: in the first week the owner often had a session open) |
| 1 Nov | Repairs (a red test, a conflict, a broken deploy) wake the agent at once, with their own cap | a recorded repair: red pull request to pushed fix in about a minute |
| 2 Nov | The merge queue updates and retests only the next in line | with 7 waiting it had cost about 28 runs (~400 min) and queued runners for nothing |
| 2 Nov | A branch behind main only by files the tests don't cover merges on its green run | no retest for docs or workflow changes landing in between |
| 1 Nov | main deploys through a deploy hook that bundles merges | merge to live in a median 2 min, without hitting Vercel's daily limit |
| 17 Nov | A silent agent alerts the owner after 12 hours, not 36 | the 15–16 Nov gap went unnoticed for over a day |

## Decisions that kept it free

**GitHub Actions** (2,000 free minutes a month for a private repository). On 1 Nov, the busiest
day, the minutes ran out after about 850 workflow runs; a raised budget lasted about an hour (1,110
minutes, $6.70), because every waiting pull request was retested after each merge. On 2 Nov the $10
budget was gone too: 3,740 minutes in November so far by GitHub's billing page (all workflows),
85% of them on browser tests by its count, at about 17 billed minutes a test run, on every push.
The records' Tests workflow alone has 2,907 (78%); the rest of that share was most likely the
deploy check's live browser test, which the records don't break out. Then nothing ran: no tests, merges, deploy checks or feedback
pipeline. The fixes, in order: tests only on pull requests and only once they are ready to merge;
outdated runs cancelled; only the next in line retested; phone size only; 3 machines instead of 5
(each job is billed in whole minutes plus setup, so fewer, fuller machines: about 15 billed minutes
a run instead of 21, same wall time); and a **self-hosted runner** in the owner's home lab (2 Nov),
which GitHub doesn't bill, with GitHub's machines as the fallback. From the records: the Tests
workflow used 2,907 billed minutes on 1–2 Nov and none after; 2,032 job minutes ran on the home
runner instead. Making the repository public would make Actions free, but the players' messages are
in its issues, so it stays private (the public copy is a cleaned snapshot).

**Vercel** (Hobby: 100 deployments a day). Hit on 1 and 2 Nov, when every push built a preview.
Now only `main` and wish branches (previews for players) build, and main through a deploy hook with
its own budget of 80 a day; the deploy check recognises the limit and doesn't revert.

**Supabase** (free: 500 MB, paused when idle). The database grew from 71 to 83 MB during the
owner's two-week review of the free tiers and the agent (mid-November; a private issue); the daily health check keeps it awake.

**Claude** (a flat $100/month plan, shared with the owner's other projects). There is no bill per
token; the cost is the plan's usage limits, which are shared and only visible as a percentage:

- 9 Nov: 65–70% of the weekly limit used.
- 15–16 Nov: the agent didn't run at all; the likely, unconfirmed cause is heavy use by another
  project on the same plan. A player's wish waited 37 hours for a first reply and a bug 22 hours.
  Since then a silent agent alerts the owner after 12 hours.
- 19–20 Nov: the agent's own budget check read 96% of the weekly limit and stopped it (it stops at
  a set line so the owner's own work isn't locked out); a player's bug waited about 23 hours, past the new
  12-hour alert, until the weekly reset, after which 7% was used.
- Limits that protect the plan: 10 rounds a day plus 5 urgent, 20 for questions and 5 repairs; at most 2 fixes or 1
  feature per run in the early daily check.

What the runs would have cost at API list prices (from the sessions' own figures; not money spent):
a routine agent run $0.29–0.76; one run on a larger model $7.80; the interactive session that built the
first version in 11 days (21–31 Oct) and went on to 8 Nov, about $980 for its 18 days, almost all of it reading back its own long context. The agent eval's runs reported
72–111k tokens each.

## The model and the tooling

Which model the agent runs on was not a deliberate choice for most of the period: its scheduled task
sets none, so it follows the account's default, which was a medium model in early November, a larger
one on one day, and the large one by December. The history shows no task that a smaller model failed
and a larger one then did. The recorded quality miss (replies without the agreed pictures) wasn't
about the model; it became the picture gate.

**Experiment 2** ([evals/agent/experiments.md](../evals/agent/experiments.md), 24 runs, planned in writing before the runs)
varied the model and how much the agent checks its own work, on three real bugs with hidden tests
written from the real fixes:

| Condition | Fixed | Own test holds 10× | Minutes | Tokens |
|---|---|---|---|---|
| large model, checks its work (baseline, from the pilot) | 6/6 | 5/6 | 2.2 | 96k |
| medium model | 6/6 | 6/6 | 1.4 | 82k |
| small model | 4/6 | 5/6 | 2.0 | 91k |
| large, runs nothing | 6/6 | 5/6 | 1.2 | 95k |
| large, plus before/after screenshots | 6/6 | 6/6 | 2.7 | 105k |

By the rule set before the runs, none of these differs from the baseline (the small model's 4 of 6
gives p = 0.23; the baseline was the pilot's runs a few hours earlier, not run alongside): six runs on three small, clearly described bugs can only detect a collapse. What
they do show: the small model twice kept a half-written message but not its kind (a wish came back
as a bug report), which the hidden test caught; not running anything saved a minute and no tokens,
and left one test that never passed; looking cost about a quarter more time (runs partly batched, so a rough figure) and a tenth more
tokens, and changed no outcome on cases
where the tests already check what the player sees. Note what caught the misses: the hidden test and
the ten-fold repeat, which are the experiment's own instruments, not gates of the real loop. There,
the small model's partial fix would most likely have merged (its own tests passed), and so would a
flaky test; only the player, looking at the picture of the fix or reporting again, would have caught
them. The models are Claude models of one family in three sizes; the exact versions aren't in this
repository, because the coding agent that wrote this repository is set up not to put model names into what it commits.

**Why this stack.** The app is TypeScript, React and Playwright, the kind of code these models have
seen most of. The tests, the pictures and the live check all use the same tool (Playwright), which
the agent drives itself: it reproduces a bug in a test, fixes it, and takes a picture of the fixed
screen at phone size from test data. How much the models' familiarity with web code contributes
can't be separated here: there is no second stack to compare with, and the experiment's cases are
all in this one.

## What isn't known

- **No comparison.** Nothing here shows the loop is faster, safer or cheaper than a person, a team or
  another setup; only how it behaved, and the experiment's within-loop comparisons.
- **The agent's own checks leave no record** in the history, so their share of what was caught is
  unknown outside the experiment.
- **Attended or not.** In the first weeks the owner often had a Claude Code session open; some fast
  early replies may be his.
- **Plan usage per task is invisible**, so the share of the $100 that the loop uses isn't known.
- **Small numbers**: two players, 13 of their conversations, 92 merged pull requests, 24 experiment
  runs.
