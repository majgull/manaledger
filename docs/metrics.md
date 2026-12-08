# Measuring the loop

How well the feedback loop works, measured from its own history rather than described:
`scripts/loop-metrics.mjs`. It is descriptive (what happened, with how sure we can be), not an
experiment: there is no comparison group, and the numbers are small.

## Two steps

1. **Collect** (needs read access to this repository):
   `node scripts/loop-metrics.mjs --until 2026-12-07 --records metrics/loop-records.json --json src/pages/made-metrics.json`.
   It reads issues, their comments, pull requests, the merge bot's comments and the runs of the
   Tests workflow (with each failed run's jobs) through `gh api`, and writes one record per
   conversation, pull request and test run: dates, hours, counts and yes/no. No issue numbers,
   nicknames (players become P1, P2 …), text or links. `--until` fixes the last day, so a re-run on
   the same history gives the same records; `--cache <dir>` keeps the GitHub answers.
2. **Analyse** (needs only the records): `node scripts/loop-metrics.mjs --from metrics/loop-records.json`
   prints the report; `--json <file>` also writes the figures. Every figure comes from the records,
   so anyone with them can check the arithmetic and try other definitions.

The page "How it's made" reads `src/pages/made-metrics.json`. After collecting again, commit both
files in the same pull request.

## What is counted

**Period.** From the agent's first reply into the app (`<!-- ai -->`, 1 Nov 2026) to `--until`.
Messages before it were answered by hand (counted as excluded).

**Conversations** are issues labelled `feedback`, sorted into four groups:

| Group | Rule |
|---|---|
| Players | First line "**Bug** from <nickname>, …", and the nickname is not one the app marks "(the owner, in the app)" |
| The owner's own | Label `owner`, or the sender is one of the owner's nicknames (from before the label existed) |
| Forwarded chats | Label `chat`: messages the owner copied in from a chat |
| Proposals | Label `proposal`: opened by the agent's ideas round |

Not counted: weekly reports and evaluations (`report`, `evaluation`), automation alerts (`health`),
tests (a `Testkonto`/`Nutzer-` sender, a test title such as "Live-Test … bitte ignorieren", or the
owner's closing note "Closed: the owner's test").

**Per conversation:**

- *First reply*: hours from the message to the agent's first `<!-- ai -->` comment that is not the
  automatic "✅ live" note.
- *Report to live*: hours from the message to the first "✅ Die Änderung ist jetzt live" / "The
  change is live now" note, which the deploy check posts once the change is deployed and its live
  check passed. For wishes this includes the player's own time to answer the preview.
- *Outcome*: live; closed without a change (answered, not needed or declined); open and not live.
- *Owner took part*: the owner answered on it in the app, a "Decision: …" issue names it, or an
  internal note records his decision. Not counted for the owner's own and forwarded chats.
- *A pull request belongs to it* when it says `Feedback: #n` or closes it (`Fixes #n`).
- *Went live more than once*: two or more live notes, so a second change was needed.
- *Wrote again after live*: any later message from the player, thanks included (a weak signal).
- *Screen*: the first part of the page address the message was sent from (`/decks/…` → `deck`).
- *Stages*: hours from the message to the first pull request opened for it, and to the first one
  merged. With the first reply and "live", they split the way from report to live into waiting for
  the agent, the agent's work, the tests and gates (and, for wishes, the player's "passt"), and the
  deploy.

**A change that broke something.** Automatic, an upper bound: a bug (from anyone) on the same screen
within 7 days after a change went live. The screens are coarse, so most of these are unrelated. Each
flagged pair is then read by hand: did the later bug come from that change? The judgements are in
the script (`FOLLOW_UPS`, with a one-line reason each); on 7 Dec 2 of 7 flagged pairs did (a new
button placed too close to another; a fix that missed one way to trigger the same bug). Bugs on
another screen or later than 7 days aren't looked for.

**Pull requests** opened since the period began, by Dependabot or written with Claude Code. **Test
runs** of the Tests workflow, each sorted as: success; cancelled (a newer commit replaced it);
skipped (not marked ready yet); *code* (a type check, lint or test step failed); *machinery* (no job
started, a job failed before its steps, or a set-up, download or wake-up step failed); *flaky* (a
code failure the same commit passed later). "The tests caught something" means a merged pull request
had at least one code failure before its green run. Gates: which of the merge bot's messages a pull
request got (conflict, tests failing, needs an update, needs pictures, needs the player's ok, needs
the owner), and whether it merged later. A pull request closed unmerged counts as *carried* when its
closing comment says a later one carried its branch ("Carried by #n", "Merged as part of #n"). For
merged pull requests: hours from opening to merging.

**What a test run costs:** its wall time (start to last update), its jobs, their job minutes (each
job rounded up to a whole minute, as GitHub bills them), how many of those ran on GitHub's machines
(billed against the plan's free minutes) and how many on the home runner (`infra/runner`, label
`manaledger`; not billed). Only the Tests workflow is counted; the other workflows (merge bot, deploy
check, feedback pipeline) are not counted here; in early November the tests were 85% of all minutes
(docs/decisions.md). "A green run" is a successful run with
more than one job (the full suite), so the time a merge waits for the tests. The report also counts how many merged pull
requests and test runs fall on the first two days, when the loop itself was being built: most of both.

## Statistics

Proportions with Wilson 95% intervals. Times as median, 75th percentile and maximum (they are
skewed: nights, weekends, the agent's rounds), the median with a percentile bootstrap 95% interval
(10,000 resamples, fixed seed; none below 5 values). With samples this small the bootstrap interval
is too narrow rather than too wide: read it as a rough lower bound on the uncertainty.

## Limits

- **Small and close.** Two players (friends of the owner) started 13 conversations; the owner
  started 13 of his own. Nothing here generalises to other apps, users or teams.
- **No comparison.** There is no baseline (the same reports handled by a person, or by the agent
  without the gates), so nothing here says the loop is faster or better than something else.
- **Attended or not.** In the first weeks the owner often had a Claude Code session open while
  building the loop. The history doesn't record whether a reply or pull request came from the
  scheduled agent or from a session he started, so the fast early replies may partly be his.
- **"Live" is not "fixed for the player".** A live note means deployed and checked by the live
  check, not that the player confirmed it; only "went live more than once" and "wrote again" hint
  at fixes that didn't hold.
- **The tests only see what reaches CI.** The agent runs the tests of the area it touched before
  asking for a merge; failures there leave no record. "Caught something" counts only failures in CI.
- **One judge.** The follow-up judgements were made by Claude reading both conversations, with no
  second reader; they are few and listed, so they can be checked.
- **Rules on text.** Groups, live notes and owner involvement are read from markers and wording; a
  conversation outside GitHub (a chat, a call) is invisible. The rules above are the whole method:
  change one and the figures change, which the records make easy to try.
- **Test runs on 1–2 Nov.** Most "machinery" failures come from those two days, when GitHub Actions
  ran out of minutes; they say nothing about the code.
