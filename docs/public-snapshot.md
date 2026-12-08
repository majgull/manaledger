# The public copy of the code

The repository stays private: its issues hold the players' conversations, its history the names used
while it was built, and the app's source the friends' jokes and words. For people who want to read
how the loop is built (the "How it's made" page, applications), `scripts/public-snapshot.mjs` copies
the parts that make it, at one point in time:

- `CLAUDE.md`, `docs/` (the agents' instructions, decisions, operations), `.github/` (workflows, the
  merge bot and its test), `supabase/` (migrations), `scripts/` and `metrics/` (the anonymous
  records the loop's figures come from, [metrics.md](metrics.md)), from `HEAD` only: no history, no
  issues, no pull requests;
- left out: the app's source, its browser tests and pictures (the demo shows the app), the checks
  against the live app, the self-hosted runner's setup (the owner's home network), the Dependabot
  settings, and the files of the hidden extras;
- replaced: the players' and the owner's nicknames, the old name, the database project, its public
  key and the friends' app's address; narrative details about single players and verbatim quotes
  trimmed (also in migration comments);
- a new `README.md` that says what the copy is, what is left out, links to the demo and shows the
  measured figures (from `src/pages/made-metrics.json`, the same file the page reads);
- a check at the end that fails on any private name, key, invite code or e-mail address, and on an
  edit that no longer finds its text (so a changed doc can't slip through unedited), and that runs
  the two commands the README offers (the merge bot's test, recomputing the figures) in the copy.

```bash
node scripts/public-snapshot.mjs /tmp/public-copy
```

The copy goes to its own repository (`majgull/manaledger`), created private; the owner reads it and
makes it public. Its workflows sit in `.github/workflows-reference/`, where GitHub doesn't run them:
they need the private repository's secrets, and a self-hosted runner must never serve a public
repository. A new copy replaces the files there in one
commit. When a new private name or detail appears (a new player, a host, a hidden extra), add it to
the script's lists before the next copy.
