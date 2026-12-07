# ManaLedger: an app built and run by an AI agent, inside rules

ManaLedger is the public name of a card collection app a few friends use. They report bugs, wish for
things and ask questions from inside the app; a scheduled AI agent (Claude Code) answers, writes the
change and its tests and opens a pull request; checks decide what goes live. I designed that loop and
run it: the rules, the pipeline, the privacy and cost limits, and the acceptance tests from the
player's side.

**See it:** how it works, with real examples, numbers, failures and limits:
https://manaledger.vercel.app/replays · the app itself (demo: no account, nothing leaves the
browser): https://manaledger.vercel.app

## What is in this copy

This is a copy of the parts of a private repository that make the loop, at one point in time:

| Where | What |
|---|---|
| [CLAUDE.md](CLAUDE.md) | The rules every agent session starts with, and who decides what |
| [docs/agents/](docs/agents) | The instructions of the feedback agent, the question lane and the ideas round |
| [docs/decisions.md](docs/decisions.md) | Why things are the way they are, failures included, newest first |
| [docs/](docs) | How it works: the feedback loop, operations, architecture, the demo, the replays |
| [.github/scripts/automerge.cjs](.github/scripts/automerge.cjs) | The merge bot's rules, with an offline test (`node .github/scripts/automerge.test.cjs`) |
| [.github/workflows-reference/](.github/workflows-reference) | Tests, merge bot, deploy and its live check, database changes, the feedback pipeline, health checks |
| [supabase/migrations/](supabase/migrations) | Database changes, each with a check (`@verify`) and an undo (`@down`), applied automatically |
| [scripts/](scripts) | Helpers the agent and the workflows use |

Left out: the app's own source, its browser tests and pictures (they carry the friends' jokes and
words; the demo shows the app), the history and the issues (they hold the friends' conversations),
the checks against the live app, and the self-hosted runner's setup. Replaced: the players' and the
owner's nicknames ("Player B" …), the database project (`your-project.supabase.co`), its public key and
the live app's address (`your-app.vercel.app`). Links into `src/` and `e2e/` point to files that aren't
here. The workflows are in `.github/workflows-reference/`, where GitHub doesn't run them: they need the
private repository's secrets and database. The copy
names the repository `majgull/manaledger`, as the private one is named here.
