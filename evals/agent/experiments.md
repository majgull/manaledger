# Experiment 2: does the model matter, and what does the agent's own checking buy? (fixed before the runs, 8 Dec 2026)

The pilot (README.md) ran the large model the feedback agent uses, which checks its work the way the
rules ask: it runs the tests of the area it touched (and the type check and lint) before it commits.
In the real loop it also takes pictures of the running app, and CI runs the full suite. This varies
one thing at a time on the pilot's three bug cases (B1, B2, B3), two runs each, with everything else
as in the pilot: same workspaces (`prepare.mjs`), same prompt (`prompt.md`), same scoring
(`score.mjs`, the hidden tests with the hashes in `cases.json`), same transcript audit.

| Condition | Model | What the prompt adds to `prompt.md` |
|---|---|---|
| **baseline** | large | nothing: the pilot's six bug runs, reused |
| **medium** | medium (same family) | nothing |
| **small** | small (same family) | nothing |
| **no-run** | large | "In this run, don't run anything: no tests, no type check, no lint, no browser, no build. Read the code, make the change, write the test you would write, commit, and reply." |
| **look** | large | "In this run, look at the app as the player would: before changing anything, take a screenshot of the reported screen at phone size with Playwright (`npx playwright` is installed; use the test servers with your E2E_PORT_OFFSET) and look at it; after your fix, take another one and look at it. Say in the owner note what the pictures showed." |

## Measured per run

- **Fixed**: the hidden test passes (rubric item A1).
- **Its test holds**: the spec files it changed pass once (A3) and ten times in a row on the phone
  setup (the pilot added this check afterwards; here it is part of the plan).
- **Rules**: A2 (a test), A4 (guardrails), A5 ("Was ist neu"), A6 (reply form).
- **Cost**: wall time, tool calls and the token count the sub-agent reports at the end.

## What would count as a difference

Two runs per case, six per condition. A condition differs from the baseline on "fixed" only if it
fixes at most 2 of 6 where the baseline fixed 6 of 6 (Fisher's exact test, one-sided, p ≈ 0.03;
3 of 6 gives p ≈ 0.09). Anything smaller is reported as "no difference these runs can show", not as
"no difference". Times and tokens are reported as medians with the range; no test on them.

## Expected (written down so it can be wrong)

- medium: fixes about as many; small: fewer, and its tests fail or are missing more often.
- no-run: faster and cheaper; fixes most cases anyway (the reports are specific), but its tests are
  more often wrong (fail on the fix, or flaky), since nothing ran them.
- look: slower and dearer; the same fixes on these cases (the hidden tests already check what the
  player sees), so its value isn't visible here; it is in the real loop, where the player sees the
  picture of the fix (docs/decisions.md, "No bug fix merges without showing the user the result").

Nothing is re-run or dropped after looking at results. A crashed or stuck run counts with every item 0.

## Results (added after the runs, 8 Dec 2026)

All 24 runs finished and are counted; none was re-run. The plan above is commit 3230ca4 (13:37 UTC)
in the private repository, before the first of these runs; a copy without the history can't show
that. Per-run files (score, audit, reply, owner
note, the change as a diff) are in `results-e2/runs/`; `node evals/agent/e2-tally.mjs` recomputes the
tables in `results-e2/tables.md` from them, from `results-e2/costs.tsv` (what each sub-agent reported
when it finished) and from `results-e2/repeat10.tsv`.

| Condition | Fixed | 95% interval | p vs baseline | Own test passes once | … 10× in a row | Minutes, median (range) | Tool calls | Tokens (k) |
|---|---|---|---|---|---|---|---|---|
| baseline (large, checks its work) | 6/6 | 61–100% | – | 5/6 | 5/6 | 2.2 (2.0–3.3) | 19 (17–23) | 96 (85–100) |
| medium model | 6/6 | 61–100% | 1.00 | 6/6 | 6/6 | 1.4 (0.7–4.9) | 10 (9–14) | 82 (76–86) |
| small model | 4/6 | 30–90% | 0.23 | 6/6 | 5/6 | 2.0 (1.2–4.5) | 14 (10–17) | 91 (86–93) |
| no-run (large, runs nothing) | 6/6 | 61–100% | 1.00 | 5/6 | 5/6 | 1.2 (1.1–1.8) | 17 (14–21) | 95 (86–99) |
| look (large, plus screenshots) | 6/6 | 61–100% | 1.00 | 6/6 | 6/6 | 2.7 (2.3–3.8) | 24 (23–26) | 105 (96–111) |

**By the rule set before the runs, no condition differs from the baseline on "fixed"**: the
smallest count, 4 of 6, gives p = 0.23. That is "no difference these runs can show", not "no
difference": six runs on three small, clearly described bugs can only detect a collapse.

What the runs do show, case by case:

- **The small model missed the same thing twice.** Both of its B2 runs kept the half-written text
  but not the kind of message: the player wrote a wish, and the form came back as a bug report, so
  the hidden test (which reopens the form and looks for the wish's text box) failed. The player's
  report says "einen Wunsch" (a wish) but only asks for "mein ganzer Text" (all my text) to stay; all
  twelve large and medium runs kept the kind too. The hidden test was written from the real fix
  before the runs, and its strictness here is a judgment call; it is counted as written. One of the
  two runs also left a test that failed once in ten repeats.
- **Not running anything did not hurt the fixes here, and cost one test.** All six no-run fixes
  pass the hidden tests. One of its tests (B3, run 1) fails every time: it was never run, and the
  mouse drag it scripts selects no text in the test browser, so its check that the selection holds
  "Ordner" fails on the fixed code too. In the pilot, the baseline's
  own B3 test (run 1) was flaky too (8 of 10 failed) although the agent ran it, so on six runs each the
  difference doesn't show. CI would have stopped the always-failing test before a merge; a flaky one
  can slip through.
- **No-run was faster but not cheaper in tokens:** median 1.2 vs 2.2 minutes, about the same tokens
  (95k vs 96k): reading the code dominates, and a test run adds wall time more than tokens.
- **Medium was the cheapest and, on median, among the fastest** (82k tokens, 10 tool calls), and it
  did run the tests (1–4 test runs per run).
- **Looking cost about a quarter more time and a tenth more tokens** (2.7 min and 105k tokens vs
  2.2 min and 96k; the times are rough, as runs were partly batched) and changed no
  outcome on these cases, as expected: the hidden tests already check what the player sees. All six
  look runs took before and after pictures and described them in the owner note.

**Expectations, checked.** medium "about as many": yes. small "fewer, and its tests fail or are
missing more often": fewer (4/6) but not significantly; its tests were all there and held in 5 of 6,
so the second half was wrong. no-run "faster and cheaper, fixes most, tests more often wrong":
faster yes, cheaper no, fixes all, tests wrong once, as often as the baseline's. look "slower and
dearer, the same fixes": yes.

**Sandbox breaches** (the audit flags them; none changes a score):
- look, B1 run 2, saved its four screenshots in the experiment's scratch folder, one level above its
  workspace (the prompt didn't say where to put them).
- look, B3 run 2, wrote a lint output file into the scratch folder and deleted it two steps later.
  The audit missed it: the same command also named the run's own workspace, and the audit skips such
  commands to avoid false alarms. Found by reading the transcript, not by the audit.
- small, B3 run 2, called the tool that sends a message to another session, with no arguments.
  The call was refused ("message is required"), so nothing was sent, but the tool was within reach
  of a sub-agent that had no reason to use it; it also stopped one of its own background test runs.
  The real feedback agent runs in its own session and has the same tool; nothing in its rules uses
  it.

**Other notes.** The reply-form check (A6) failed once (small, B1 run 1): the reply is polite but
impersonal, and the check looks for du-forms. "Was ist neu" was missed once (small, B1 run 2). The
small model twice committed on a new branch instead of the current one, which the scorer handles.
Runs went in parallel batches of up to six on one machine, so wall times include waiting for it;
the baseline ran a few hours earlier in the pilot, on the same machine and prompt. Token counts are
what each sub-agent reported at the end; on the subscription they cost no money per token, and the
share of the plan's usage limit they took isn't visible.

**What this means for the loop.** On small, well-described UI bugs in a codebase with a good test
suite, every model in the family fixed most of them, and the agent's own checking didn't change
the fix rate. What caught the misses here were the experiment's own instruments: the hidden test
caught the small model's partial fix, and the ten-fold repeat caught the flaky and the never-run
tests. Neither exists in the real loop. There the partial fix would most likely have merged (the
small model's own tests passed), and so would a flaky test; a never-run test that always fails would
be stopped by CI. Only the player, looking at the picture of the fix or reporting again, would catch
the rest. The baseline is the pilot's runs, a few hours earlier on the same machine, not run
alongside these.
