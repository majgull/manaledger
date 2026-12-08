# ManaLedger: an app maintained by an AI agent, inside rules

A card collection app a few friends use. They report bugs, wish for things and ask questions from
inside the app. A scheduled AI agent (Claude Code) answers them, writes the change and its tests and
opens a pull request. A merge bot, not the agent, decides what goes live, by checks the agent's
pull requests can't change without the owner's yes. The known gaps are [tested and listed](docs/red-team.md);
the biggest: the agent works with the owner's GitHub token. The deploy builds only what the merge bot
merged (checked against GitHub's record of who updated main) and alerts the owner to anything else,
but with that token the agent could still hide such a merge from the check, and a migration or
workflow in it takes effect before the alert is read; only its instructions forbid that. This repository holds
the rules, gates and pipeline that make that loop: what I designed and run. It started as a weekend
project and is an experiment with two players, not a product.

**How it was built:** the code, these docs included, was written by Claude Code under the rules
here. My part is the system: who decides what, which rules are enforced by code instead of left to
the agent's instructions, the privacy and cost limits, testing results from the player's side, and
changing the system each time it failed. The docs call me "the owner".

**See it working:** [How it's made](https://manaledger.vercel.app/replays): real conversations
replayed side by side with what happened behind them, numbers, failures and limits. The app itself
as a [demo](https://manaledger.vercel.app) (no account; nothing leaves the browser).

## The loop

```
player: 💬 in the app ──► issue (+ screenshot, page data, app version)
                              │
             scheduled agent: answers, asks back, or writes the change + tests ──► pull request
                              │                       (a wish: preview first, then the player's "passt")
                     merge bot: up to date? tests green on 3 machines? bug fix shows before/after
                              │ pictures? wish answered? ─ no ─► label, agent woken
                              ▼
                     deploy ──► check of the live app (reverts only what it can blame) ──► "it's live"
                              │
            health check: anyone waiting 12 h? ──► alert to the owner's app
```

## Measured

2026-11-01 to 2026-12-07, from the issue, pull request and test history
([how, and the limits](docs/metrics.md)). Small numbers, so the intervals matter as much as the medians:

| | |
|---|---|
| Conversations started by players | 13, from 2 players (friends; one sent all 5 of theirs in one sitting on day 2); 8 live, 2 closed without a change, 3 open. The owner's own (13), forwarded chats and proposals are counted apart |
| First reply | 10 of 13 within an hour, 3 after more than 12 h (on days the agent didn't run or had stopped at the plan's limit); median 5 min, longest 37 h |
| Report to live | 4 of 8 within an hour (3 of them one player's sitting on day 2), 4 after more than 12 h, the longest 10 days. Two clusters: the median (12 h) describes none of them |
| Where the time goes | from a bug fix's pull request to its merge (tests and gates): median 9 min, then 2 min to deploy (n = 10 bugs answered within an hour, all 2026-11-02 to 2026-11-07, 6 of them the owner's own). The two player bugs after that week took about a day each, waiting for the agent; their checks took about 10 minutes |
| A full test run | median 7 min on 3 machines (n = 173); GitHub-billed test minutes 2,907 on the first two days, none after 2026-11-02 (a self-hosted runner) |
| Changes that caused a later bug | 2 of the 17 that could be checked (23 conversations' changes went live; for the rest the screen is unknown), read by hand among bugs on the same screen within 7 days: a lower bound |
| Pull requests merged | 92 (plus 4 dependency updates), all after a green test run; in 6 the tests had failed on the code first; 0 revert pull requests (the deploy check's automatic reverts on 1 Nov, three good changes, aren't counted). 63 of them on the first two days, when the loop itself was being built |
| Test runs | 501; 14 failed on the code, 141 on the machinery (mostly two days without Actions minutes) |
| Closed without the owner taking part | 9 of 10 (95% CI 60%–98%), as far as the history shows: in the first week he often had a session open, which leaves no trace |
| Cost | a $100/month Claude plan with usage caps, shared with the owner's other work (the loop's share isn't known); a test machine at home; $10 once for test minutes; free tiers otherwise. The session that built the first version would have cost about $980 at API list prices (covered by the plan) |

The fast times are from the first week, when the owner often had a session open, which leaves no trace
in the history. There is no comparison group: these describe this loop, they don't show it beats
another way of working.

**What was measured, and when.** The figures cover 1 Nov to 7 Dec, under the merge bot as it was
then: green tests, up to date, a picture for bug fixes. The player's-answer gate came on 7 Dec; the
guardrail gate, answers checked against the database and the data gates on 8 Dec. Against the red
team's bad changes, the bot of the period stops 5 of 31. About half the pull requests merged in the
period (50 of 103 pull-request merges on main, counted from the private history and not in the records; the owner's own pull requests included, which the records' 96 leave out) changed files the guardrail gate now watches: most built the pipeline
itself, in the owner's sessions or by the agent, which the history doesn't tell apart. After the
first two days the loop merged 29 pull requests, and every player's message came from one player.
The measurements, the red team and the evaluations were built on 7 and 8 Dec, after the period.

**Who did what in them.** The owner set the bar (no number without its definition, denominator and
uncertainty; no player data), asked the questions (does the model's size matter, what do the agent's
own checks and pictures buy, what gets past the gates) and decided what to keep and fix after each
review. Claude Code designed the cases, rubrics and decision rules, ran everything and wrote it up;
three independent agent reviews checked the result against the records. Nobody graded runs by hand.
The models are Claude models; their exact versions aren't in this repository, because the coding agent that wrote this repository is set up not to put model names into what it commits
(the owner can name them). The AI judge wasn't checked against a person's grades.

The arithmetic can be checked: [metrics/loop-records.json](metrics/loop-records.json) holds one anonymous record per conversation,
pull request and test run, and `node scripts/loop-metrics.mjs --from metrics/loop-records.json` recomputes
every figure from it. Applying the counting rules to the private history can't be checked from here.

## Start here

1. **[CLAUDE.md](CLAUDE.md)**: the rules every agent session starts with, ending in "who decides what"
   (the agent, the player, the owner).
2. **[.github/scripts/automerge.cjs](.github/scripts/automerge.cjs)**: the merge bot. Its header is
   the spec; [its test](.github/scripts/automerge.test.cjs) runs it against a fake GitHub:
   `node .github/scripts/automerge.test.cjs`.
3. **[docs/red-team.md](docs/red-team.md)**: bad changes fed on purpose to the real merge bot (31: 25
   held back, 6 got through) and database runner (8: 3 missed, 2 more found only after the harm was done), each named; what it found and
   what changed. Written by the agent that built the gates, so a regression suite of known holes.
   `node scripts/red-team.mjs` reruns the merge bot's cases.
4. **[evals/agent/](evals/agent/README.md)**: a small pilot evaluation of the agent itself: three past
   bugs replayed against hidden tests, an unclear report, a prompt injection and an e-mail address,
   two runs each, with the rubric fixed beforehand (self-attested: its commit is in the private
   history, and commit times are set locally, so even there it isn't proof), two runs of one AI judge that didn't know which run it read, and every run published. All six
   bug runs fixed the bug; one of the tests the agent wrote was flaky. Small and at the ceiling: the
   README says what it can't show. [Experiment 2](evals/agent/experiments.md) (24 runs, planned in writing before them; self-attested in the same way)
   varies the model size and how much the agent checks its own work.
5. **[docs/fast-safe-cheap.md](docs/fast-safe-cheap.md)**: how the loop got fast enough, safe enough
   and cheap enough at once: each verification layer with what it costs and catches, the decisions
   behind the speed and the free tiers, the usage-limit incidents, with numbers.
6. **[docs/decisions.md](docs/decisions.md)**: why things are the way they are, failures included.
   Three to start with: "A silent agent alerts the owner after 12 hours", "No bug fix merges without
   showing the user the result", "Limits that don't depend on the agent's good behaviour".
7. **[supabase/migrations/](supabase/migrations)**: every database change with a check (`@verify`)
   and an undo (`@down`), applied and undone automatically
   ([the rules](supabase/migrations/README.md), [the parser](scripts/migrate-parse.mjs)).
8. **Tests**: the app has 294 Playwright tests in 64 files, run at phone size (and at desktop size where the layout differs), against
   a mock card service and a local sync server. Three examples:
   [a player's bug turned into a test](e2e/chartaxis.spec.ts) (the price line above the chart),
   [the 💬 feedback flow](e2e/feedback.spec.ts) and [the page's figures recomputed from the records](e2e/replay.spec.ts).
9. **[docs/agents/](docs/agents)**: the agent's instructions; [docs/](docs) for everything else.

## Reading this copy

It is a copy of part of a private repository, at one point in time:

- **`.github/workflows-reference/`** is `.github/workflows/` in the original, moved so GitHub doesn't
  run it here. The files keep naming `.github/workflows/`.
- **`#123`** numbers are the private repository's issues and pull requests. The records in
  `metrics/` were collected from it too (their `source` names this copy only because names are
  replaced), and the commits that fixed the evaluations' plans before their runs are in its history,
  which this copy doesn't have.
- **Not here:** the app's source (`src/`), most of its browser tests (`e2e/`: 294 tests in
  64 files; three are here as examples, not runnable without the app), the history and the
  issues (they hold the friends' conversations), and a few helpers named in the docs.
- **Replaced:** the database project (`your-project`), the live app's address (`your-app`), the
  players' and the owner's nicknames.

Shared for reading; all rights reserved.
