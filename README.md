# ManaLedger: an app maintained by an AI agent, inside rules

A card collection app a few friends use. They report bugs, wish for things and ask questions from
inside the app. A scheduled AI agent (Claude Code) answers them, writes the change and its tests and
opens a pull request. Code, not the agent, decides what goes live. This repository holds the rules,
gates and pipeline that make that loop: what I designed and run.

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

Five weeks with a few friends: 35 conversations; first reply at a median of 12 minutes (1 in 4 waited
over 22 hours); report to live at a median of 9 hours; 108 merged pull requests; the owner asked 3
times; $100 a month (the Claude plan) and free tiers otherwise.

## Start here

1. **[CLAUDE.md](CLAUDE.md)**: the rules every agent session starts with, ending in "who decides what"
   (the agent, the player, the owner).
2. **[.github/scripts/automerge.cjs](.github/scripts/automerge.cjs)**: the merge bot. Its header is
   the spec; [its test](.github/scripts/automerge.test.cjs) runs it against a fake GitHub:
   `node .github/scripts/automerge.test.cjs`.
3. **[docs/decisions.md](docs/decisions.md)**: why things are the way they are, failures included.
   Three to start with: "A silent agent alerts the owner after 12 hours", "No bug fix merges without
   showing the user the result", "Limits that don't depend on the agent's good behaviour".
4. **[supabase/migrations/](supabase/migrations)**: every database change with a check (`@verify`)
   and an undo (`@down`), applied and undone automatically
   ([the rules](supabase/migrations/README.md), [the parser](scripts/migrate-parse.mjs)).
5. **[docs/agents/](docs/agents)**: the agent's instructions; [docs/](docs) for everything else.

## Reading this copy

It is a copy of part of a private repository, at one point in time:

- **`.github/workflows-reference/`** is `.github/workflows/` in the original, moved so GitHub doesn't
  run it here. The files keep naming `.github/workflows/`.
- **`#123`** numbers are the private repository's issues and pull requests.
- **Not here:** the app's source (`src/`), its browser tests (`e2e/`), the history and the issues
  (they hold the friends' conversations), and a few helpers named in the docs.
- **Replaced:** the database project (`your-project`), the live app's address (`your-app`), the
  players' and the owner's nicknames.

Shared for reading; all rights reserved.
