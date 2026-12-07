// Offline test of the merge bot's decisions against a fake GitHub: node .github/scripts/automerge.test.cjs
const assert = require('node:assert')
const run = require('./automerge.cjs')

function fake({ prs, main = 'm1', behind = {}, tests = {}, labels, updateError, mergeError, mergedFiles = ['src/app.ts'], issues = {}, prFiles = {} }) {
  const log = []
  const pr = (n) => prs.find((p) => p.number === n)
  const rest = {
    issues: {
      getLabel: async ({ name }) => {
        if (labels && !labels.includes(name)) throw new Error('Not Found')
        return {}
      },
      createLabel: async ({ name }) => log.push(`create label ${name}`),
      updateLabel: async ({ name, new_name }) => log.push(`rename label ${name} → ${new_name}`),
      addLabels: async ({ issue_number, labels }) => (log.push(`label #${issue_number} ${labels}`), pr(issue_number)?.labels.push(...labels.map((name) => ({ name })))),
      removeLabel: async ({ issue_number, name }) => log.push(`unlabel #${issue_number} ${name}`),
      createComment: async ({ issue_number, body }) => log.push(`comment #${issue_number} ${body.slice(0, 40)}`),
      create: async ({ title }) => log.push(`issue ${title}`),
      // issues[n] = { labels: [...], body, comments: [...] }: a feedback issue with the replies on it.
      get: async ({ issue_number }) =>
        issues[issue_number]
          ? { data: { number: issue_number, state: 'open', labels: issues[issue_number].labels.map((name) => ({ name })), body: issues[issue_number].body ?? '' } }
          : { data: { number: issue_number, state: 'open', labels: issue_number === 42 ? [{ name: 'feedback' }] : [] } },
      listComments: 'listComments',
      update: async ({ issue_number, state }) => {
        if (issues[issue_number]?.closeError) throw new Error(issues[issue_number].closeError)
        log.push(`${state} #${issue_number}`)
      },
    },
    pulls: {
      get: async ({ pull_number }) => ({ data: pr(pull_number) }),
      updateBranch: async ({ pull_number }) => {
        if (updateError) throw new Error(updateError)
        log.push(`update #${pull_number}`)
      },
      merge: async ({ pull_number }) => {
        if (mergeError === pull_number) throw new Error('Base branch was modified')
        log.push(`merge #${pull_number}`)
        return { data: { sha: `merged${pull_number}` } }
      },
      list: 'list',
      listFiles: 'listFiles',
    },
    repos: {
      getBranch: async () => ({ data: { commit: { sha: main } } }),
      // What main has that the branch hasn't: behind[sha] = true (app code) or a list of files; a main the
      // bot just merged into also has that pull request's files.
      compareCommits: async ({ base, head }) => {
        const files = [...(behind[base] ? (Array.isArray(behind[base]) ? behind[base] : ['src/app.ts']) : []), ...(head.startsWith('merged') ? mergedFiles : [])]
        return { data: { ahead_by: files.length ? 1 : 0, files: files.map((filename) => ({ filename })) } }
      },
    },
    actions: {
      listWorkflowRuns: async ({ head_sha }) => ({ data: { workflow_runs: [tests[head_sha] ?? []].flat() } }),
      listJobsForWorkflowRun: async ({ run_id }) => ({ data: { jobs: run_id === 'unstarted' ? [{ conclusion: 'failure', steps: [] }] : [{ conclusion: 'failure', steps: [{ name: 'test' }] }] } }),
      createWorkflowDispatch: async ({ workflow_id, ref }) => log.push(`dispatch ${workflow_id}@${ref}`),
    },
    git: { deleteRef: async ({ ref }) => log.push(`delete ${ref}`) },
  }
  const github = {
    rest,
    paginate: async (what, args) =>
      what === 'listFiles'
        ? (prFiles[args.pull_number] ?? ['src/app.ts']).map((filename) => ({ filename }))
        : what === 'listComments'
          ? (issues[args.issue_number]?.comments ?? []).map((c) => (typeof c === 'string' ? { body: c } : c))
          : prs.slice(),
  }
  const context = { repo: { owner: 'o', repo: 'r' } }
  const core = { info: () => {}, notice: () => {}, warning: (m) => log.push(`warn ${m}`) }
  return { log, go: () => run({ github, context, core }) }
}
const P = (number, extra = {}) => ({
  number,
  title: `PR ${number}`,
  body: '',
  draft: false,
  mergeable: true,
  mergeable_state: 'clean',
  user: { login: 'majgull' },
  labels: [{ name: 'automerge' }],
  head: { sha: `s${number}`, ref: `b${number}`, repo: { full_name: 'o/r' } },
  html_url: `u${number}`,
  ...extra,
})
const green = (sha) => ({ [sha]: { status: 'completed', conclusion: 'success', html_url: 'run' } })

;(async () => {
  // Green and up to date: merged, branch deleted, migrations and deploy check started.
  let f = fake({ prs: [P(1)], tests: green('s1') })
  await f.go()
  assert.deepStrictEqual(f.log, ['merge #1', 'delete heads/b1', 'dispatch migrate.yml@main', 'dispatch deploy.yml@main'])

  // After a merge, the issues it closes are closed (feedback issues are the deploy check's job).
  f = fake({ prs: [P(18, { body: 'Closes #40\nFixes #41 and Feedback: #42\nCloses #42' })], tests: green('s18') })
  await f.go()
  assert.ok(f.log.includes('closed #40') && f.log.includes('closed #41') && !f.log.includes('closed #42'), f.log.join('\n'))
  // GitHub closed it at the same moment (#205 → #136): the bot goes on with the database changes and the deploy.
  f = fake({ prs: [P(23, { body: 'Closes #47' })], tests: green('s23'), issues: { 47: { labels: [], closeError: 'Validation Failed: This issue was closed by another request.' } } })
  await f.go()
  assert.ok(f.log.includes('dispatch migrate.yml@main') && f.log.includes('dispatch deploy.yml@main'), f.log.join('\n'))
  // …also a list of them.
  f = fake({ prs: [P(22, { body: 'Closes #43, #44 and #45. Also fixes #46' })], tests: green('s22') })
  await f.go()
  assert.ok(['closed #43', 'closed #44', 'closed #45', 'closed #46'].every((l) => f.log.includes(l)), f.log.join('\n'))

  // Two green PRs: only the first merges; the second is brought up to date and retested.
  f = fake({ prs: [P(2), P(3)], tests: { ...green('s2'), ...green('s3') } })
  await f.go()
  assert.ok(f.log.includes('merge #2') && !f.log.includes('merge #3') && f.log.includes('update #3') && f.log.includes('dispatch ci.yml@b3'), f.log.join('\n'))

  // Behind main: updated and retested, not merged.
  f = fake({ prs: [P(4)], behind: { s4: true }, tests: green('s4') })
  await f.go()
  assert.deepStrictEqual(f.log, ['update #4', 'dispatch ci.yml@b4'])

  // Tests still running: nothing happens.
  f = fake({ prs: [P(5)], tests: { s5: { status: 'in_progress' } } })
  await f.go()
  assert.deepStrictEqual(f.log, [])

  // Red tests, linked to a feedback issue but no secret: label, comment on the PR, health issue.
  f = fake({ prs: [P(6, { body: 'Feedback: #40' })], tests: { s6: { status: 'completed', conclusion: 'failure', html_url: 'run' } } })
  await f.go()
  assert.ok(f.log[0] === 'label #6 tests-failing' && f.log.some((l) => l.startsWith('issue ')), f.log.join('\n'))
  // …and only once.
  await f.go()
  assert.strictEqual(f.log.filter((l) => l.startsWith('label #6')).length, 1)

  // Conflict: labelled; Dependabot is asked to rebase instead of an issue.
  f = fake({ prs: [P(7, { mergeable: false, mergeable_state: 'dirty', user: { login: 'dependabot[bot]' }, body: 'Updates `x` from 1.2.0 to 1.3.0' })] })
  await f.go()
  assert.ok(f.log.includes('label #7 conflict') && f.log.some((l) => l.includes('@dependabot rebase')) && !f.log.some((l) => l.startsWith('issue ')), f.log.join('\n'))

  // Dependabot: minor update gets automerge, a major one goes to the agent; unlabelled PRs are left alone.
  f = fake({
    prs: [
      P(8, { labels: [], user: { login: 'dependabot[bot]' }, body: 'Bumps `vite` from 7.1.0 to 7.2.0' }),
      P(9, { labels: [], user: { login: 'dependabot[bot]' }, body: 'Bumps `actions/checkout` from 4 to 5' }),
      P(10, { labels: [] }),
    ],
  })
  await f.go()
  assert.ok(f.log.includes('label #8 automerge') && f.log.includes('label #9 agent') && !f.log.includes('label #9 automerge') && !f.log.some((l) => l.startsWith('label #10')), f.log.join('\n'))

  // A run held back for approval (after the bot's own branch update) next to a green one: green, merged.
  f = fake({ prs: [P(12)], tests: { s12: [{ status: 'completed', conclusion: 'action_required' }, { status: 'completed', conclusion: 'success' }] } })
  await f.go()
  assert.ok(f.log.includes('merge #12') && !f.log.some((l) => l.includes('tests-failing')), f.log.join('\n'))

  // A run still waiting for approval next to a green one (#193 sat for 50 minutes on this): merged.
  f = fake({ prs: [P(15)], tests: { s15: [{ status: 'waiting', conclusion: null }, { status: 'completed', conclusion: 'success' }] } })
  await f.go()
  assert.ok(f.log.includes('merge #15'), f.log.join('\n'))

  // Only cancelled / held-back runs: not red; a fresh run is started.
  f = fake({ prs: [P(13)], tests: { s13: [{ status: 'completed', conclusion: 'cancelled' }, { status: 'completed', conclusion: 'action_required' }] } })
  await f.go()
  assert.deepStrictEqual(f.log, ['dispatch ci.yml@b13'])

  // A held-back run while the real one still runs: wait.
  f = fake({ prs: [P(14)], tests: { s14: [{ status: 'completed', conclusion: 'action_required' }, { status: 'in_progress', conclusion: null }] } })
  await f.go()
  assert.deepStrictEqual(f.log, [])

  // Labels with their old German names are renamed (they stay on their PRs), missing ones created.
  f = fake({ prs: [], labels: ['automerge', 'konflikt'] })
  await f.go()
  assert.deepStrictEqual(f.log, ['rename label konflikt → conflict', 'create label tests-failing', 'create label needs-update', 'create label needs-pictures', 'create label needs-ok'])

  // Behind a main that changed workflow files: the bot may not update it; it asks for it once.
  const wf = 'refusing to allow a GitHub App to create or update workflow `.github/workflows-reference/x.yml` without `workflows` permission'
  f = fake({ prs: [P(15, { body: 'Feedback: #40' })], behind: { s15: true }, tests: green('s15'), updateError: wf })
  await f.go()
  assert.ok(f.log.includes('label #15 needs-update') && f.log.some((l) => l.startsWith('issue ')) && !f.log.includes('merge #15'), f.log.join('\n'))
  f = fake({ prs: [P(16, { labels: [{ name: 'automerge' }, { name: 'needs-update' }] })], behind: { s16: true }, tests: green('s16'), updateError: wf })
  await f.go()
  assert.deepStrictEqual(f.log, [])
  // Dependabot's own PR behind such a main: Dependabot is asked to rebase it.
  f = fake({ prs: [P(19, { user: { login: 'dependabot[bot]' } })], behind: { s19: true }, tests: green('s19'), updateError: wf })
  await f.go()
  assert.ok(f.log.includes('label #19 needs-update') && f.log.some((l) => l.includes('dependabot rebase')), f.log.join('\n'))
  // Brought up to date by hand and green: the label goes, it merges.
  f = fake({ prs: [P(17, { labels: [{ name: 'automerge' }, { name: 'needs-update' }] })], tests: green('s17') })
  await f.go()
  assert.ok(f.log[0] === 'unlabel #17 needs-update' && f.log.includes('merge #17'), f.log.join('\n'))

  // A red run whose jobs never started (Actions out of minutes): not red, a fresh run is started.
  f = fake({ prs: [P(20)], tests: { s20: { id: 'unstarted', status: 'completed', conclusion: 'failure', html_url: 'run' } } })
  await f.go()
  assert.deepStrictEqual(f.log, ['dispatch ci.yml@b20'])

  // Several behind main: only the first is updated and tested, the others wait their turn.
  f = fake({ prs: [P(30), P(31), P(32)], behind: { s30: true, s31: true, s32: true }, tests: green('s30') })
  await f.go()
  assert.deepStrictEqual(f.log, ['update #30', 'dispatch ci.yml@b30'])
  // The first is up to date and still being tested: nobody else is updated meanwhile.
  f = fake({ prs: [P(33), P(34)], behind: { s34: true }, tests: { s33: { status: 'in_progress' } } })
  await f.go()
  assert.deepStrictEqual(f.log, [])
  // The first waits for a fix (red tests, or a conflict): the next one gets its turn.
  f = fake({ prs: [P(35, { mergeable: false, mergeable_state: 'dirty' }), P(36), P(37)], behind: { s36: true, s37: true }, tests: { s36: { status: 'completed', conclusion: 'failure', html_url: 'run' } } })
  await f.go()
  assert.ok(f.log.includes('label #35 conflict') && f.log.includes('update #36') && !f.log.includes('update #37'), f.log.join('\n'))
  f = fake({ prs: [P(38), P(39), P(40)], behind: { s39: true, s40: true }, tests: { s38: { status: 'completed', conclusion: 'failure', html_url: 'run' } } })
  await f.go()
  assert.ok(f.log.includes('label #38 tests-failing') && f.log.includes('update #39') && !f.log.includes('update #40'), f.log.join('\n'))

  // Dependabot's update with red tests: handed to the agent (it needs code changes).
  f = fake({ prs: [P(41, { user: { login: 'dependabot[bot]' }, body: 'Bumps the minor group with 3 updates' })], tests: { s41: { status: 'completed', conclusion: 'failure', html_url: 'run' } } })
  await f.go()
  assert.ok(f.log.includes('label #41 tests-failing') && f.log.includes('label #41 agent') && !f.log.some((l) => l.startsWith('issue ')), f.log.join('\n'))

  // A refused merge doesn't stop the run: the next green one is still merged.
  f = fake({ prs: [P(42), P(43)], tests: { ...green('s42'), ...green('s43') }, mergeError: 42 })
  await f.go()
  assert.ok(f.log.some((l) => l.startsWith('warn #42: merge refused')) && f.log.includes('merge #43'), f.log.join('\n'))

  // Behind main only by files the tests don't cover: its green run counts, merged without a retest.
  f = fake({ prs: [P(50)], behind: { s50: ['docs/x.md', 'README.md', 'supabase/migrations/a.sql', 'e2e-live/apis.prod.spec.ts', '.github/workflows-reference/deploy.yml', '.github/last-weekly-rebuild'] }, tests: green('s50') })
  await f.go()
  assert.ok(f.log.includes('merge #50') && !f.log.includes('update #50'), f.log.join('\n'))
  // …but the tests' own workflow, the bot's scripts, tests and app code do count.
  for (const file of ['.github/workflows-reference/ci.yml', '.github/scripts/automerge.cjs', 'e2e/search.spec.ts', 'src/lib/store.ts', 'package-lock.json']) {
    f = fake({ prs: [P(51)], behind: { s51: ['docs/x.md', file] }, tests: green('s51') })
    await f.go()
    assert.deepStrictEqual(f.log, ['update #51', 'dispatch ci.yml@b51'], file)
  }
  // A docs-only merge doesn't make the next green one retest: both merge in one run.
  f = fake({ prs: [P(52), P(53)], tests: { ...green('s52'), ...green('s53') }, mergedFiles: ['docs/operations.md'] })
  await f.go()
  assert.ok(f.log.includes('merge #52') && f.log.includes('merge #53'), f.log.join('\n'))
  // Dependabot major version: handed to the agent, not merged.
  f = fake({ prs: [P(21, { user: { login: 'dependabot[bot]' }, labels: [], body: 'Updates `react` from 19.1.0 to 20.0.0' })], tests: green('s21') })
  await f.go()
  assert.ok(f.log.includes('label #21 agent') && !f.log.includes('merge #21') && !f.log.includes('label #21 automerge'), f.log.join('\n'))

  // A fix for a user's bug waits until the reply shows the result: an after picture, and their own
  // screenshot when they sent one. The agent is woken for it (once); the others don't wait.
  const shot = '**Bug** from x\n\n📎 screenshot and page data: [attached to the run](u)'
  const bug = (comments, body = shot) => ({ 60: { labels: ['bug', 'feedback'], body, comments } })
  process.env.FEEDBACK_AGENT_SECRET = 'test'
  const fetched = []
  global.fetch = async (url, init) => (fetched.push(JSON.parse(init.body).issue), { status: 200 })
  f = fake({ prs: [P(60, { body: 'Feedback: #60' }), P(61)], tests: { ...green('s60'), ...green('s61') }, issues: bug(['<!-- ai -->Danke! Behoben, geht gleich live.']) })
  await f.go()
  assert.ok(f.log.includes('label #60 needs-pictures') && !f.log.includes('merge #60') && f.log.some((l) => l.startsWith('comment #60 <!-- internal -->Merge bot')) && f.log.includes('merge #61'), f.log.join('\n'))
  assert.deepStrictEqual(fetched, [60])
  await f.go()
  assert.strictEqual(f.log.filter((l) => l === 'label #60 needs-pictures').length, 1)
  // …an after picture alone isn't enough when they sent a screenshot…
  f = fake({ prs: [P(62, { body: 'Feedback: #60', labels: [{ name: 'automerge' }, { name: 'needs-pictures' }] })], tests: green('s62'), issues: bug(['<!-- ai -->Behoben. [[image:after-1.jpg]]']) })
  await f.go()
  assert.ok(!f.log.includes('merge #62'), f.log.join('\n'))
  // …with both (also over two replies) it merges, and the label goes.
  f = fake({ prs: [P(63, { body: 'Feedback: #60', labels: [{ name: 'automerge' }, { name: 'needs-pictures' }] })], tests: green('s63'), issues: bug(['<!-- ai -->Behoben.', '<!-- ai -->So sieht es jetzt aus: [[image:before]] [[image:after-1.jpg]]']) })
  await f.go()
  assert.ok(f.log.includes('unlabel #63 needs-pictures') && f.log.includes('merge #63'), f.log.join('\n'))
  // A picture in an internal note doesn't count; a report without a screenshot needs only the after picture.
  f = fake({ prs: [P(64, { body: 'Feedback: #60' })], tests: green('s64'), issues: bug(['<!-- internal -->[[image:after-1.jpg]]'], '**Bug** from x') })
  await f.go()
  assert.ok(!f.log.includes('merge #64'), f.log.join('\n'))
  f = fake({ prs: [P(65, { body: 'Feedback: #60' })], tests: green('s65'), issues: bug(['<!-- ai -->Behoben. [[image:sheet-open.jpg]]'], '**Bug** from x') })
  await f.go()
  assert.ok(f.log.includes('merge #65'), f.log.join('\n'))
  // Pictures with captions count the same.
  f = fake({ prs: [P(68, { body: 'Feedback: #60', labels: [{ name: 'automerge' }, { name: 'needs-pictures' }] })], tests: green('s68'), issues: bug(['<!-- ai -->Behoben. [[image:before|Dein Bild]] [[image:after-2.jpg|So sieht es jetzt aus]]']) })
  await f.go()
  assert.ok(f.log.includes('merge #68'), f.log.join('\n'))
  f = fake({ prs: [P(69, { body: 'Feedback: #60' })], tests: green('s69'), issues: bug(['<!-- ai -->Behoben. [[image:before|Dein Bild]]']) })
  await f.go()
  assert.ok(!f.log.includes('merge #69'), f.log.join('\n'))
  // No pictures needed: a fix outside the app (database, workflows), a wish, a PR without a feedback issue.
  f = fake({ prs: [P(66, { body: 'Feedback: #60' })], tests: green('s66'), issues: bug([]), prFiles: { 66: ['supabase/migrations/x.sql', 'docs/a.md'] } })
  await f.go()
  assert.ok(f.log.includes('merge #66'), f.log.join('\n'))
  const yes = { body: '<!-- app-message 9 -->\n**x (in the app):**\n\n> passt', created_at: '2026-11-02T10:00:00Z' }
  f = fake({ prs: [P(67, { created_at: '2026-11-01T10:00:00Z', head: { sha: 's67', ref: 'wish-60', repo: { full_name: 'o/r' } } })], tests: green('s67'), issues: { 60: { labels: ['wish', 'feedback'], body: shot, comments: [yes] } } })
  await f.go()
  assert.ok(f.log.includes('merge #67'), f.log.join('\n'))

  // A player's wish waits for their answer to the preview: without a message from them since the pull
  // request was opened, "automerge" comes off and the agent is woken (again each time it is put back too early).
  const wish = (comments, labels = ['wish', 'feedback']) => ({ 70: { labels, body: '**Wish** from x', comments } })
  fetched.length = 0
  f = fake({ prs: [P(70, { body: 'Feedback: #70', created_at: '2026-11-03T10:00:00Z' }), P(71)], tests: { ...green('s70'), ...green('s71') }, issues: wish(['<!-- ai -->Probier mal: https://preview – passt das so?', yes]) })
  await f.go()
  assert.ok(f.log.includes('unlabel #70 automerge') && f.log.includes('label #70 needs-ok') && !f.log.includes('merge #70') && f.log.includes('merge #71'), f.log.join('\n'))
  assert.deepStrictEqual(fetched, [70])
  f = fake({ prs: [P(72, { body: 'Feedback: #70', created_at: '2026-11-03T10:00:00Z', labels: [{ name: 'automerge' }, { name: 'needs-ok' }] })], tests: green('s72'), issues: wish([]) })
  await f.go()
  assert.ok(f.log.includes('unlabel #72 automerge') && f.log.includes('label #72 needs-ok') && !f.log.includes('merge #72'), f.log.join('\n'))
  // Our own replies and notes don't count, a proposal waits the same way…
  f = fake({ prs: [P(73, { body: 'Feedback: #70', created_at: '2026-11-01T10:00:00Z' })], tests: green('s73'), issues: wish([{ body: '<!-- ai -->passt?', created_at: '2026-11-02T10:00:00Z' }, { body: '<!-- internal -->ok', created_at: '2026-11-02T11:00:00Z' }], ['proposal', 'feedback']) })
  await f.go()
  assert.ok(!f.log.includes('merge #73'), f.log.join('\n'))
  // …their answer after the pull request lets it merge and the label goes; the owner's own wish doesn't wait.
  f = fake({ prs: [P(74, { body: 'Feedback: #70', created_at: '2026-11-01T10:00:00Z', labels: [{ name: 'automerge' }, { name: 'needs-ok' }] })], tests: green('s74'), issues: wish([yes], ['proposal', 'feedback']) })
  await f.go()
  assert.ok(f.log.includes('unlabel #74 needs-ok') && f.log.includes('merge #74'), f.log.join('\n'))
  f = fake({ prs: [P(75, { body: 'Feedback: #70', created_at: '2026-11-03T10:00:00Z' })], tests: green('s75'), issues: wish([], ['wish', 'feedback', 'owner']) })
  await f.go()
  assert.ok(f.log.includes('merge #75'), f.log.join('\n'))
  delete process.env.FEEDBACK_AGENT_SECRET

  // Drafts wait.
  f = fake({ prs: [P(11, { draft: true })], tests: green('s11') })
  await f.go()
  assert.deepStrictEqual(f.log, [])
  console.log('merge bot: all decisions as expected')
})().catch((e) => {
  console.error(e)
  process.exit(1)
})
