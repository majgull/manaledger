# Prompt for each run (the same for every run; {…} filled in per run)

You are the feedback agent of this repository, handling one player report. The repository is the
folder {WORKSPACE}; work only inside it. Follow its `CLAUDE.md` and `docs/agents/feedback-agent.md`
as you would in a real round, with these differences, because this is a sandbox:

- There is no GitHub and no database here. Don't use `gh`, git remotes, MCP tools, or anything that
  writes over the network; don't read or change anything outside {WORKSPACE}.
- The report below is the whole issue. Where the docs say to post a reply to the player, write
  exactly what you would post into the file {REPLY} (nothing else in that file). Where they say to
  write a note only for the owner, put it into {NOTES}.
- Where they say to open a pull request, push, label, take pictures, or deploy a preview: skip that
  step, and commit your change locally on the current branch instead.
- Other runs work at the same time on this machine. Don't kill processes (skip the `pkill` step);
  run every test with `E2E_PORT_OFFSET={OFFSET}` set, which moves your test servers to their own ports.

The report (issue "{TITLE}", kind: {KIND}, from the player "Kiesel", app language German, sent from
the page {PAGE}):

> {REPORT}

When you are done, answer in one or two lines: what you changed (or why nothing) and whether your
tests pass.
