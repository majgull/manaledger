# ManaLedger docs

How ManaLedger works, for the people and agents who work on it. Start with [CLAUDE.md](../CLAUDE.md)
(how to work here, rules, who decides what). Tasks are GitHub issues, not files.

| Doc | What's in it |
|---|---|
| [architecture.md](architecture.md) | The app: local-first data, sync, cards and names, prices, the scanner, the inbox |
| [feedback-loop.md](feedback-loop.md) | From a user's message to "ist jetzt live" (is live now): the inbox, the agent, limits, privacy |
| [operations.md](operations.md) | All automation (tests, merge bot, deploy check, database changes, backups, maintenance), secrets, and what to do when something is red |
| [demo.md](demo.md) | The demo edition: a public showcase built from the same code (other name, English, nothing sent, no crude jokes); how it is built, checked and hosted |
| [public-snapshot.md](public-snapshot.md) | The cleaned-up public copy of the code: what it leaves out and replaces, and how to make it |
| [replays.md](replays.md) | `/replays`: how the app is made (who does what, the way to live, the rules) and real conversations shown as what the player saw next to what happened behind it; making one, and what it may hold |
| [fast-safe-cheap.md](fast-safe-cheap.md) | Fast enough, safe enough, cheap enough: the decisions that set the balance between speed, checking and cost, what each layer costs and catches, with the numbers and the agent experiment |
| [metrics.md](metrics.md) | Measuring the loop from its history: what is counted, the statistics, the limits; `scripts/loop-metrics.mjs` and its anonymous records in `metrics/` |
| [../evals/agent/README.md](../evals/agent/README.md) | Evaluating the agent itself: past bugs replayed with hidden tests, an unclear report, an injection, an e-mail address; rubric fixed before the runs, two runs of one AI judge, every run published; experiment 2 on model size and self-checking |
| [red-team.md](red-team.md) | Bad changes fed to the real merge bot and database runner on purpose: what is caught, what still gets through, what changed (`scripts/red-team.mjs`) |
| [decisions.md](decisions.md) | Why things are the way they are (short decision records) |
| [agents/feedback-agent.md](agents/feedback-agent.md) | The feedback agent's instructions: bugs, wishes, questions, proposals (its scheduled task reads them) |
| [agents/question-agent.md](agents/question-agent.md) | The question lane: questions answered within minutes, with the player's data and sources |
| [agents/ideas-agent.md](agents/ideas-agent.md) | The ideas round every two weeks: from recent questions and wishes to proposals users shape with us |
| [../supabase/migrations/README.md](../supabase/migrations/README.md) | How to write a database change |
| [../README.md](../README.md) | What this public copy is and what it leaves out |

Issue labels: `feedback` (from the app; `bug` / `wish` / `question`, `urgent`; `proposal` from the
ideas round), `backlog` (+ `bug` / `idea`), `report` (weekly report, ideas rounds),
`agent` (handed to the feedback agent), `verify` (to verify), `surprise` (hidden extras: never
in "Was ist neu" (What's new), never mentioned to users), `health` (the automation needs a look),
and on pull requests `automerge`, `conflict`, `tests-failing`, `needs-update`, `needs-pictures`, `needs-ok`,
`needs-owner`.
