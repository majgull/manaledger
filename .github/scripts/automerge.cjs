// The merge bot (run by .github/workflows/automerge.yml). GitHub's own auto-merge and branch
// protection need a paid plan for private repositories, so this does the same job:
//
//   * Pull requests labelled "automerge" are merged (squash) once their branch contains the latest
//     main and the Tests run for exactly that commit is green.
//   * A branch behind main gets main merged in ("update branch"), then a fresh Tests run; only one
//     branch at a time (the lowest number not waiting for a fix), the others wait their turn. Behind
//     only by files the tests don't cover (docs, migrations, other workflows): its green run counts.
//   * A branch the bot may not update (main changed workflow files, which the workflow token can't
//     write): label "needs-update", handled like a conflict (merge main in by hand, push).
//   * A conflict, or red tests: label "conflict" / "tests-failing"; the feedback agent is woken for the
//     linked feedback issue (PR body "Feedback: #n" or branch fix-n / wish-n), otherwise a "health"
//     issue tells the owner. Dependabot is asked to rebase its own PRs.
//   * A fix for a user's bug report that changes the app (src/) waits until the reply on their issue
//     shows the result: an "after" picture, and their own screenshot next to it when they sent one
//     (label "needs-pictures"; the agent is woken). A reply with a picture starts the bot again.
//   * A wish or proposal a player asked for waits for their answer to the preview: a message from them
//     in the app (an "app-message" comment on the issue) written after the pull request was opened.
//     Without one the bot takes "automerge" off again (label "needs-ok"; the agent is woken) and the
//     agent puts it back after their yes. The bot can't tell what the message says; that "passt"
//     (it's right) means yes is the agent's reading. The owner's own wishes don't wait.
//     The message counts only as the database has it (agent_app_answer): an answer on that issue,
//     written after the pull request. A comment alone proves nothing: anyone who can start a workflow
//     can post one that looks like an app answer (docs/red-team.md).
//   * A pull request that changes the guardrails themselves (this bot, the workflows, the agent's rules
//     and instructions, the test setup) or removes tests or checks waits for the owner: "automerge"
//     comes off, label "needs-owner", and an issue labelled "owner" asks him in his app. His answer
//     there, as the database has it (an answer from his account on that issue, written after the
//     branch's newest commit and saying yes), lets it merge once "automerge" is back. Dependabot's
//     version updates don't wait. The agent pushes with the owner's token, so nothing on GitHub alone
//     can be the yes: the comment only points to the answer in the database, which only his app writes.
//   * Dependabot updates without a major version jump get "automerge" automatically.
//   * After a merge: database changes (migrate.yml) and the deploy (deploy.yml, which then starts the check of the live app)
//     are started, since a merge made with the workflow token starts no workflows by itself.
module.exports = async ({ github, context, core, db }) => {
  const { owner, repo } = context.repo
  // The database's functions for the pipeline (with the workflows' secret); the test passes its own.
  const rpc =
    db ??
    (async (fn, args) => {
      if (!process.env.FEEDBACK_AGENT_SECRET) return null
      const r = await fetch(`${process.env.SUPABASE_URL}/rest/v1/rpc/${fn}`, {
        method: 'POST',
        headers: { apikey: process.env.SUPABASE_ANON_KEY, Authorization: `Bearer ${process.env.SUPABASE_ANON_KEY}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ secret: process.env.FEEDBACK_AGENT_SECRET, ...args }),
      })
      return r.ok ? r.json() : null
    })
  /** The app answer a comment points to (`<!-- app-message N -->`), as the database has it, or null. */
  async function answerBehind(c) {
    const id = /^<!-- app-message (\d+) -->/.exec(c.body ?? '')?.[1]
    if (!id || c.user?.login !== 'github-actions[bot]') return null
    const rows = await rpc('agent_app_answer', { message_id: Number(id) }).catch(() => null)
    return (Array.isArray(rows) ? rows[0] : rows) ?? null
  }
  const rest = github.rest
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms))
  const names = (pr) => pr.labels.map((l) => l.name)
  // A label that still has its old (German) name is renamed, so it stays on its pull requests.
  const ensureLabel = (name, color, old) =>
    rest.issues.getLabel({ owner, repo, name }).catch(async () => {
      if (old && (await rest.issues.getLabel({ owner, repo, name: old }).then(() => true, () => false)))
        return rest.issues.updateLabel({ owner, repo, name: old, new_name: name })
      return rest.issues.createLabel({ owner, repo, name, color })
    })
  await ensureLabel('automerge', '0e8a16')
  await ensureLabel('conflict', 'b60205', 'konflikt')
  await ensureLabel('tests-failing', 'd93f0b', 'tests-rot')
  await ensureLabel('needs-update', 'd93f0b')
  await ensureLabel('needs-pictures', 'fbca04')
  await ensureLabel('needs-ok', 'fbca04')
  await ensureLabel('needs-owner', 'b60205')

  const linked = (pr) => Number(/Feedback:\s*#(\d+)/i.exec(pr.body ?? '')?.[1] ?? /^(?:fix|wish)-(\d+)/.exec(pr.head.ref)?.[1] ?? 0) || null

  /** Tell someone, once per PR and reason: wake the agent for its feedback issue, or open a health issue. */
  async function alert(pr, label, text, todo = 'Please fix it (merge main into the branch and resolve the conflict, or repair the tests; then push).') {
    if (names(pr).includes(label)) return
    await rest.issues.addLabels({ owner, repo, issue_number: pr.number, labels: [label] })
    await rest.issues.createComment({ owner, repo, issue_number: pr.number, body: `🤖 Merge bot: ${text}` })
    if (pr.user.login === 'dependabot[bot]') {
      if (label === 'conflict' || label === 'needs-update') await rest.issues.createComment({ owner, repo, issue_number: pr.number, body: '@dependabot rebase' })
      // An update that breaks the tests needs code changes: the feedback agent's (its daily run takes
      // items labelled "agent"); otherwise it would come back red with every later update.
      if (label === 'tests-failing') {
        await ensureLabel('agent', '5319e7')
        await rest.issues.addLabels({ owner, repo, issue_number: pr.number, labels: ['agent'] })
      }
      return
    }
    const issue = linked(pr)
    if (issue && process.env.FEEDBACK_AGENT_SECRET) {
      await rest.issues.createComment({ owner, repo, issue_number: issue, body: `<!-- internal -->Merge bot: PR #${pr.number}: ${text} ${todo}` })
      const r = await fetch(`${process.env.SUPABASE_URL}/rest/v1/rpc/agent_wake`, {
        method: 'POST',
        headers: { apikey: process.env.SUPABASE_ANON_KEY, Authorization: `Bearer ${process.env.SUPABASE_ANON_KEY}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ secret: process.env.FEEDBACK_AGENT_SECRET, issue }),
      })
      core.info(`woke the agent for #${issue}: ${r.status}`)
      return
    }
    if (label === 'needs-owner') return // the owner is asked on his own issue already
    await ensureLabel('health', 'e99695')
    await rest.issues.create({ owner, repo, title: `ManaLedger: PR #${pr.number} needs a look`, labels: ['health'], body: `${text}\n\n${pr.html_url}` })
  }

  /**
   * The Tests result for this exact commit: 'green', 'red' (with the run), 'running', or 'none'.
   * Runs that never really ran don't count: GitHub holds back runs started by the bot's own branch
   * update for approval ("action_required"), newer pushes cancel older runs, and a push before the
   * branch had "automerge" skips every job (ci.yml); 'none' then starts the tests.
   */
  async function tests(sha) {
    const { data } = await rest.actions.listWorkflowRuns({ owner, repo, workflow_id: 'ci.yml', head_sha: sha, per_page: 10 })
    // Runs held back for approval are "waiting" (or "action_required") until they end as
    // action_required: they never run, so they neither count nor keep the bot waiting.
    const held = (r) => ['waiting', 'action_required', 'requested', 'pending'].includes(r.status) && r.conclusion == null
    const real = data.workflow_runs.filter((r) => !['action_required', 'cancelled', 'skipped', 'neutral', 'stale'].includes(r.conclusion ?? '') && !held(r))
    // A green run of this very commit is enough, whatever else runs for it.
    if (real.some((r) => r.conclusion === 'success')) return { state: 'green' }
    if (real.some((r) => r.status !== 'completed')) return { state: 'running' }
    const bad = real.find((r) => ['failure', 'timed_out', 'startup_failure'].includes(r.conclusion))
    if (!bad) return { state: 'none' }
    // A run whose jobs never started (e.g. GitHub Actions out of minutes) says nothing about the code:
    // treat it as not run, so a fresh run is started instead of reporting red tests.
    const { data: jobs } = await rest.actions.listJobsForWorkflowRun({ owner, repo, run_id: bad.id, per_page: 50 })
    if (jobs.jobs.length && jobs.jobs.every((j) => j.conclusion !== 'failure' || !(j.steps ?? []).length)) return { state: 'none' }
    return { state: 'red', run: bad }
  }

  /**
   * What a fix for a user's bug still has to show them before it merges (docs/agents/feedback-agent.md,
   * step 4a), or null: the reply on their issue carries a picture of the fixed app, and their own
   * screenshot ([[image:before]]) when they sent one. Only for bug reports whose fix changes the app.
   */
  async function missingPictures(pr) {
    const n = linked(pr)
    if (!n || pr.user.login === 'dependabot[bot]') return null
    const issue = (await rest.issues.get({ owner, repo, issue_number: n }).catch(() => ({ data: null }))).data
    const labels = (issue?.labels ?? []).map((l) => (typeof l === 'string' ? l : l.name))
    if (!labels.includes('feedback') || !labels.includes('bug')) return null
    const files = await github.paginate(rest.pulls.listFiles, { owner, repo, pull_number: pr.number, per_page: 100 })
    if (!files.some((f) => f.filename.startsWith('src/'))) return null
    const replies = (await github.paginate(rest.issues.listComments, { owner, repo, issue_number: n, per_page: 100 }))
      .map((c) => c.body ?? '')
      .filter((b) => b.startsWith('<!-- ai -->'))
      .join('\n')
    const missing = []
    if (!/\[\[image:(?!before[\]|])[a-z0-9._-]+(?:\|[^\]]*)?\]\]/i.test(replies)) missing.push('a picture of the fixed app (`node scripts/feedback-attach.mjs`, then its [[image:after-…]] mark)')
    if (/📎[^\n]*screenshot/.test(issue.body ?? '') && !/\[\[image:before[\]|]/.test(replies)) missing.push('their own screenshot next to it ([[image:before]])')
    return missing.length ? missing.join(' and ') : null
  }

  /**
   * Whether a wish or proposal still waits for the player's answer to its preview
   * (docs/agents/feedback-agent.md, step 4c): no message from them in the app since the pull request
   * was opened. The owner's own wishes (label "owner") are his decision and don't wait.
   */
  async function waitsForOk(pr) {
    const n = linked(pr)
    if (!n || pr.user.login === 'dependabot[bot]') return false
    const issue = (await rest.issues.get({ owner, repo, issue_number: n }).catch(() => ({ data: null }))).data
    const labels = (issue?.labels ?? []).map((l) => (typeof l === 'string' ? l : l.name))
    if (!labels.includes('feedback') || !labels.some((l) => l === 'wish' || l === 'proposal') || labels.includes('owner')) return false
    const opened = Date.parse(pr.created_at ?? 0) || 0
    const comments = await github.paginate(rest.issues.listComments, { owner, repo, issue_number: n, per_page: 100 })
    for (const c of comments.filter((c) => (c.body ?? '').startsWith('<!-- app-message') && Date.parse(c.created_at) > opened)) {
      const a = await answerBehind(c)
      if (a && a.issue === n && Date.parse(a.created_at) > opened) return false
    }
    return true
  }

  // The guardrails: what decides whether a change may go live, and what the agent is told to do.
  const GUARDED = /^(\.github\/|CLAUDE\.md$|docs\/agents\/|playwright(\.[a-z]+)?\.config\.ts$|e2e\/(helpers\.ts|build\.mjs|env\.mjs)$|tsconfig[^/]*\.json$|\.oxlintrc\.json$|scripts\/migrate(-parse)?\.mjs$|supabase\/migrations\/README\.md$)/
  const TEST_FILE = /(^e2e\/.*\.spec\.ts$|\.test\.(c|m)?[jt]s$)/
  const CHECK_LINE = /\b(test|it)(\.(only|skip|fixme|fail))?\(|\bexpect(\.poll)?\(|\bassert(\.\w+)?\(/
  const SKIP_LINE = /\b(test|it|describe)\.(skip|fixme|only)\(/

  /** Why a pull request changes the guardrails (empty: it doesn't). Dependabot's updates don't count. */
  async function guardrailChanges(pr) {
    if (pr.user.login === 'dependabot[bot]') return []
    const files = await github.paginate(rest.pulls.listFiles, { owner, repo, pull_number: pr.number, per_page: 100 })
    const why = []
    const guarded = files.filter((f) => GUARDED.test(f.filename) || GUARDED.test(f.previous_filename ?? ''))
    if (guarded.length) why.push(`changes ${guarded.map((f) => '`' + f.filename + '`').join(', ')}`)
    const gone = files.filter((f) => TEST_FILE.test(f.filename) && f.status === 'removed')
    if (gone.length) why.push(`deletes ${gone.map((f) => '`' + f.filename + '`').join(', ')}`)
    let removed = 0
    let added = 0
    let skips = 0
    for (const f of files.filter((f) => TEST_FILE.test(f.filename) && f.status !== 'removed')) {
      for (const line of (f.patch ?? '').split('\n')) {
        if (line.startsWith('-') && !line.startsWith('---') && CHECK_LINE.test(line)) removed++
        if (line.startsWith('+') && !line.startsWith('+++') && CHECK_LINE.test(line)) added++
        if (line.startsWith('+') && !line.startsWith('+++') && SKIP_LINE.test(line)) skips++
      }
    }
    // Who may read or write data is the owner's call (privacy): a database change that adds or changes
    // access to a table it doesn't create itself, or switches row level security off.
    const access = new Set()
    const data = new Set()
    for (const f of files.filter((f) => /^supabase\/migrations\/.*\.sql$/.test(f.filename) && f.status !== 'removed')) {
      // The change itself: the added lines up to its @verify / @down sections, without comments.
      const added = (f.patch ?? '').split('\n').filter((l) => l.startsWith('+') && !l.startsWith('+++')).map((l) => l.slice(1))
      const end = added.findIndex((l) => /^\s*--\s*@(verify|down)\s*$/.test(l))
      const up = (end < 0 ? added : added.slice(0, end)).map((l) => l.replace(/--.*$/, '')).join('\n')
      const name = (n) => n.replace(/"/g, '').replace(/^public\./, '').toLowerCase()
      const created = new Set([...up.matchAll(/\bcreate\s+table\s+(?:if\s+not\s+exists\s+)?([\w."]+)/gi)].map((m) => name(m[1])))
      for (const m of up.matchAll(/\b(?:create|alter|drop)\s+policy\s+(?:if\s+exists\s+)?(?:"[^"]+"|\w+)\s+on\s+([\w."]+)/gi)) if (!created.has(name(m[1]))) access.add(name(m[1]))
      for (const m of up.matchAll(/\b(?:grant|revoke)\s+[\w\s,]+?\s+on\s+(?!function\b|all\s+functions\b|schema\b|sequence\b)(?:table\s+)?([\w."]+)/gi)) if (!created.has(name(m[1]))) access.add(name(m[1]))
      for (const m of up.matchAll(/\balter\s+table\s+(?:if\s+exists\s+)?([\w."]+)\s+(?:disable|no\s+force)\s+row\s+level\s+security/gi)) access.add(name(m[1]))
      // Deleting or rewriting existing data is the owner's call too (irreversible). Statements of the
      // migration itself, not inside function bodies ($$ … $$), which run later and aren't parsed here.
      const plain = up.replace(/\$(\w*)\$[\s\S]*?\$\1\$|'(?:[^']|'')*'/g, ' ')
      for (const m of plain.matchAll(/\b(?:delete\s+from|truncate(?:\s+table)?|drop\s+table(?:\s+if\s+exists)?|update)\s+(?:only\s+)?([\w."]+)|\balter\s+table\s+(?:if\s+exists\s+)?([\w."]+)\s+(?:drop\s+column|alter\s+column\s+\S+\s+(?:set\s+data\s+)?type)/gi)) {
        const t = name(m[1] ?? m[2])
        if (!created.has(t) && !/^(set|on|of)$/.test(t)) data.add(t)
      }
    }
    if (access.size) why.push(`changes who may read or write ${[...access].map((t) => '`' + t + '`').join(', ')}`)
    if (data.size) why.push(`deletes or rewrites existing data in ${[...data].map((t) => '`' + t + '`').join(', ')}`)
    if (removed > added) why.push(`removes ${removed - added} more test or check line${removed - added === 1 ? '' : 's'} than it adds`)
    if (skips) why.push(`skips or narrows ${skips} test${skips === 1 ? '' : 's'} (\`.skip\`, \`.only\`, \`.fixme\`)`)
    return why
  }

  const decisionTitle = (pr) => `Decision: pull request #${pr.number} changes the guardrails`
  const YES = /\b(yes|ok|okay|go|passt|approved?|merge it|ja|einverstanden)\b/i
  const NO = /\b(no|nein|not|don'?t|stop|wait|warte|nicht)\b/i

  /** The owner's yes in his app on the decision issue, written after the branch's newest commit. */
  async function ownerSaidYes(pr) {
    const { data: issues } = await rest.issues.listForRepo({ owner, repo, labels: 'owner', state: 'all', per_page: 100 })
    const issue = issues.find((i) => i.title === decisionTitle(pr))
    if (!issue) return { issue: null, yes: false }
    const head = (await rest.git.getCommit({ owner, repo, commit_sha: pr.head.sha })).data
    const since = Date.parse(head.committer?.date ?? head.author?.date ?? 0) || 0
    const comments = await github.paginate(rest.issues.listComments, { owner, repo, issue_number: issue.number, per_page: 100 })
    const answers = []
    for (const c of comments.filter((c) => (c.body ?? '').startsWith('<!-- app-message') && Date.parse(c.created_at) > since)) {
      const a = await answerBehind(c)
      if (a && a.issue === issue.number && a.from_owner === true && Date.parse(a.created_at) > since) answers.push(a)
    }
    const last = answers.sort((a, b) => Date.parse(a.created_at) - Date.parse(b.created_at)).at(-1)
    const words = last?.body ?? ''
    return { issue, yes: !!last && YES.test(words) && !NO.test(words) }
  }

  /** Ask the owner in his app (once per pull request; again after new commits, on the same issue). */
  async function askOwner(pr, why, issue) {
    const body = [
      `# Pull request #${pr.number} changes the guardrails`,
      '',
      `"${pr.title}" ${why.join('; ')}. Changes like this decide what may go live or what the agent is told, so they wait for you.`,
      '',
      `Please look at it (${pr.html_url}/files) and answer here: "yes" lets it merge; anything else keeps it waiting and the agent reads your answer. New commits after your answer need a new one.`,
    ].join('\n')
    if (issue) {
      if (issue.state === 'closed') await rest.issues.update({ owner, repo, issue_number: issue.number, state: 'open' })
      return issue.number
    }
    await ensureLabel('owner', '5319e7')
    const { data } = await rest.issues.create({ owner, repo, title: decisionTitle(pr), body, labels: ['owner'] })
    // Issues the workflow token opens start no workflows: ask the one that sends it to his app.
    await rest.actions.createWorkflowDispatch({ owner, repo, workflow_id: 'feedback-propose.yml', ref: 'main', inputs: { issue: String(data.number) } }).catch((e) => core.warning(`propose: ${e.message}`))
    return data.number
  }

  const isMajorBump = (body) => [...(body ?? '').matchAll(/from `?v?(\d+)[^ `]*`? to `?v?(\d+)/g)].some((m) => m[1] !== m[2])

  let open = await github.paginate(rest.pulls.list, { owner, repo, state: 'open', base: 'main', per_page: 100 })
  for (const pr of open) {
    if (pr.user.login !== 'dependabot[bot]' || names(pr).includes('automerge')) continue
    if (!isMajorBump(pr.body)) {
      await rest.issues.addLabels({ owner, repo, issue_number: pr.number, labels: ['automerge'] })
      pr.labels.push({ name: 'automerge' })
      core.info(`#${pr.number}: Dependabot without a major version jump → automerge`)
    } else if (!names(pr).includes('agent')) {
      // Major versions can need code changes: the feedback agent reads the release notes, adapts and tests,
      // then labels it "automerge" (docs/agents/feedback-agent.md).
      await ensureLabel('agent', '1d76db')
      await rest.issues.addLabels({ owner, repo, issue_number: pr.number, labels: ['agent'] })
      pr.labels.push({ name: 'agent' })
      await rest.issues.createComment({ owner, repo, issue_number: pr.number, body: '🤖 Merge bot: a major version update, handed to the feedback agent (label "agent"): it reads the release notes, adapts the code and tests, then labels it "automerge".' })
      core.info(`#${pr.number}: Dependabot major version → agent`)
    }
  }

  let main = (await rest.repos.getBranch({ owner, repo, branch: 'main' })).data.commit.sha
  // Files the tests don't cover: a branch behind main only by changes to these keeps its green run, so
  // it isn't brought up to date and retested (and a branch behind changed workflow files, which the
  // bot may not merge into it, needn't be). The tests' own workflow and the bot's scripts do count.
  const untested = (f) => /^(docs\/|supabase\/|e2e-live\/|[^/]+\.md$|\.github\/(?!workflows\/ci\.yml$|scripts\/))/.test(f)
  // Only one branch at a time is brought up to date and tested for the next merge: once one merges,
  // every other branch is behind again, so updating and testing them all would throw away all but one
  // of those runs (GitHub Actions minutes, and runners the others wait for).
  let turn = false
  for (const pr0 of open.filter((p) => names(p).includes('automerge') && !p.draft).sort((a, b) => a.number - b.number)) {
    // GitHub computes mergeability lazily.
    let pr = (await rest.pulls.get({ owner, repo, pull_number: pr0.number })).data
    for (let i = 0; pr.mergeable === null && i < 5; i++) {
      await sleep(3000)
      pr = (await rest.pulls.get({ owner, repo, pull_number: pr.number })).data
    }
    const sha = pr.head.sha
    if (pr.mergeable === false || pr.mergeable_state === 'dirty') {
      await alert(pr, 'conflict', `The branch conflicts with main and can't be merged automatically.`)
      continue
    }
    if (names(pr).includes('conflict')) await rest.issues.removeLabel({ owner, repo, issue_number: pr.number, name: 'conflict' }).catch(() => {})
    // What main has that the branch hasn't (changes since they parted).
    const ahead = (await rest.repos.compareCommits({ owner, repo, base: sha, head: main })).data
    const behind = ahead.ahead_by > 0 && !(ahead.files && ahead.files.length < 300 && ahead.files.every((f) => untested(f.filename)))
    if (!behind && names(pr).includes('needs-update')) await rest.issues.removeLabel({ owner, repo, issue_number: pr.number, name: 'needs-update' }).catch(() => {})
    if (behind) {
      if (turn) {
        core.info(`#${pr.number}: behind main, waits its turn`)
        continue
      }
      // Bring it up to date (main merged in), then test exactly that.
      try {
        await rest.pulls.updateBranch({ owner, repo, pull_number: pr.number, expected_head_sha: sha })
        turn = true
        await sleep(4000)
        const fresh = (await rest.pulls.get({ owner, repo, pull_number: pr.number })).data
        if (pr.head.repo?.full_name === `${owner}/${repo}`)
          await rest.actions.createWorkflowDispatch({ owner, repo, workflow_id: 'ci.yml', ref: fresh.head.ref })
        core.info(`#${pr.number}: brought up to date with main (${fresh.head.sha.slice(0, 7)}), tests started`)
      } catch (e) {
        // GitHub doesn't let the workflow token write workflow files, so a branch behind a main that
        // changed some can only be updated by someone else.
        if (/workflow/i.test(e.message))
          await alert(pr, 'needs-update', `Main changed workflow files, which the merge bot may not merge into a branch. Merge main into the branch and push; the bot takes it from there.`)
        else core.warning(`#${pr.number}: update failed: ${e.message}`)
      }
      continue
    }
    const result = await tests(sha)
    if (result.state === 'running' || result.state === 'none') {
      turn = true // up to date and being tested: it is the next to merge
      if (result.state === 'none' && pr.head.repo?.full_name === `${owner}/${repo}`) await rest.actions.createWorkflowDispatch({ owner, repo, workflow_id: 'ci.yml', ref: pr.head.ref })
      core.info(`#${pr.number}: waiting for tests on ${sha.slice(0, 7)}`)
      continue
    }
    if (result.state === 'red') {
      await alert(pr, 'tests-failing', `The tests for ${sha.slice(0, 7)} failed: ${result.run.html_url}`)
      continue
    }
    if (names(pr).includes('tests-failing')) await rest.issues.removeLabel({ owner, repo, issue_number: pr.number, name: 'tests-failing' }).catch(() => {})
    // A user's bug is fixed: they see the result before it merges (it doesn't hold up the others).
    const pictures = await missingPictures(pr)
    if (pictures) {
      await alert(pr, 'needs-pictures', `Fixes the user's bug #${linked(pr)}, but the reply there doesn't show the result yet: it needs ${pictures}.`, 'Add it to your reply on the issue (or post a short one with the pictures); the bot merges as soon as it is there.')
      continue
    }
    if (names(pr).includes('needs-pictures')) await rest.issues.removeLabel({ owner, repo, issue_number: pr.number, name: 'needs-pictures' }).catch(() => {})
    // A player's wish: they said yes to the preview before it merges. "automerge" comes off, so their
    // answer (which may be "not quite") is read by the agent before anything merges.
    if (await waitsForOk(pr)) {
      await rest.issues.removeLabel({ owner, repo, issue_number: pr.number, name: 'automerge' }).catch(() => {})
      pr.labels = pr.labels.filter((l) => l.name !== 'needs-ok') // told again each time it is labelled too early
      await alert(pr, 'needs-ok', `Builds the wish #${linked(pr)}, but the player hasn't answered on the issue since this pull request was opened, so "automerge" came off again.`, 'Send them the preview link and a picture and ask whether it is right; add "automerge" again only after their yes.')
      continue
    }
    if (names(pr).includes('needs-ok')) await rest.issues.removeLabel({ owner, repo, issue_number: pr.number, name: 'needs-ok' }).catch(() => {})
    // The guardrails change only with the owner's yes: the agent can't approve its own limits.
    const why = await guardrailChanges(pr)
    if (why.length) {
      const { issue, yes } = await ownerSaidYes(pr)
      if (!yes) {
        await rest.issues.removeLabel({ owner, repo, issue_number: pr.number, name: 'automerge' }).catch(() => {})
        const n = await askOwner(pr, why, issue)
        pr.labels = pr.labels.filter((l) => l.name !== 'needs-owner') // told again each time it is labelled without his yes
        await alert(pr, 'needs-owner', `It ${why.join('; ')}: that waits for the owner's yes in his app (#${n}), so "automerge" came off again.`, 'Wait for his answer on that issue; add "automerge" again after his yes.')
        continue
      }
      if (issue && issue.state === 'open') await rest.issues.update({ owner, repo, issue_number: issue.number, state: 'closed', state_reason: 'completed' })
    }
    if (names(pr).includes('needs-owner')) await rest.issues.removeLabel({ owner, repo, issue_number: pr.number, name: 'needs-owner' }).catch(() => {})
    // Green and up to date: merge.
    // A refused merge (e.g. main moved a moment ago) mustn't stop the others; the next run retries it.
    const m = await rest.pulls
      .merge({ owner, repo, pull_number: pr.number, merge_method: 'squash', sha, commit_title: `${pr.title} (#${pr.number})` })
      .then((r) => r.data, (e) => (core.warning(`#${pr.number}: merge refused: ${e.message}`), null))
    if (!m) continue
    core.notice(`Merged #${pr.number} as ${m.sha.slice(0, 7)}`)
    // GitHub doesn't reliably close the issues named by "Closes #n" when the workflow token merges.
    // Feedback issues are left alone: the deploy check closes them once the change is live.
    // "Closes #1", also a list: "Closes #1, #2 and #3".
    const closes = [...(pr.body ?? '').matchAll(/\b(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?)\s+((?:#\d+(?:\s*,\s*|\s+and\s+)?)+)/gi)].flatMap((m) => [...m[1].matchAll(/#(\d+)/g)])
    for (const [, n] of closes) {
      const issue = (await rest.issues.get({ owner, repo, issue_number: Number(n) }).catch(() => ({ data: null }))).data
      // GitHub may close it at the same moment ("closed by another request"): never let that stop the
      // rest (the database changes and the deploy below).
      if (issue && issue.state === 'open' && !issue.pull_request && !issue.labels.some((l) => l.name === 'feedback'))
        await rest.issues
          .update({ owner, repo, issue_number: issue.number, state: 'closed', state_reason: 'completed' })
          .catch((e) => core.warning(`#${issue.number}: not closed: ${e.message}`))
    }
    main = m.sha // the others are compared with the new main: behind it, unless it only changed untested files
    if (pr.head.repo?.full_name === `${owner}/${repo}` && pr.head.ref !== 'main')
      await rest.git.deleteRef({ owner, repo, ref: `heads/${pr.head.ref}` }).catch(() => {})
    await rest.actions.createWorkflowDispatch({ owner, repo, workflow_id: 'migrate.yml', ref: 'main' }).catch((e) => core.warning(`migrate: ${e.message}`))
    // deploy.yml builds main on Vercel (bundled, only app changes) and then starts the deploy check.
    await rest.actions
      .createWorkflowDispatch({ owner, repo, workflow_id: 'deploy.yml', ref: 'main', inputs: { pr: String(pr.number), feedback: String(linked(pr) ?? '') } })
      .catch((e) => core.warning(`deploy: ${e.message}`))
    open = open.filter((p) => p.number !== pr.number)
  }
}
