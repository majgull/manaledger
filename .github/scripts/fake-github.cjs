// A fake GitHub (and database) for the merge bot: automerge.test.cjs checks its decisions with it,
// scripts/red-team.mjs feeds it bad changes. fake({...}).go() runs the bot; .log is what it did.
// The fake database: answers from the app by message id, as agent_app_answer returns them. Only these
// are real; a comment on GitHub merely points to one (`<!-- app-message N -->`).
const rows = {}
let nextId = 100
/** An answer in the app: its row in the fake database and the comment feedback-reply.yml posts for it. */
function answer(issue, text, at, { owner = false, who = 'x' } = {}) {
  const id = nextId++
  rows[id] = { issue, nickname: who, body: text, created_at: at, from_owner: owner }
  return { body: `<!-- app-message ${id} -->\n**${who} (${owner ? 'the owner, ' : ''}in the app):**\n\n> ${text}`, created_at: at, user: { login: 'github-actions[bot]' } }
}

function fake({ run = require('./automerge.cjs'), prs, main = 'm1', behind = {}, tests = {}, labels, updateError, mergeError, mergedFiles = ['src/app.ts'], issues = {}, prFiles = {}, owned = [], headDate = '2026-12-01T10:00:00Z', answers = rows }) {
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
      create: async ({ title }) => (log.push(`issue ${title}`), { data: { number: 900 } }),
      // owned: issues labelled "owner" ({ number, title, state }), with their comments in issues[n].
      listForRepo: async () => ({ data: owned }),
      // issues[n] = { labels: [...], body, comments: [...] }: a feedback issue with the replies on it.
      get: async ({ issue_number }) =>
        issues[issue_number]
          ? { data: { number: issue_number, state: 'open', labels: issues[issue_number].labels.map((name) => ({ name })), body: issues[issue_number].body ?? '' } }
          : { data: { number: issue_number, state: 'open', labels: issue_number === 42 ? [{ name: 'feedback' }] : [] } },
      listComments: 'listComments',
      update: async ({ issue_number, state }) => {
        if (owned.some((i) => i.number === issue_number)) return log.push(`${state} #${issue_number}`)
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
    git: { deleteRef: async ({ ref }) => log.push(`delete ${ref}`), getCommit: async () => ({ data: { committer: { date: headDate } } }) },
  }
  const github = {
    rest,
    paginate: async (what, args) =>
      what === 'listFiles'
        ? (prFiles[args.pull_number] ?? ['src/app.ts']).map((f) => (typeof f === 'string' ? { filename: f, status: 'modified' } : f))
        : what === 'listComments'
          ? (issues[args.issue_number]?.comments ?? []).map((c) => (typeof c === 'string' ? { body: c } : c))
          : prs.slice(),
  }
  const context = { repo: { owner: 'o', repo: 'r' } }
  const core = { info: () => {}, notice: () => {}, warning: (m) => log.push(`warn ${m}`) }
  const db = async (fn, args) => (fn === 'agent_app_answer' ? [answers[args.message_id]].filter(Boolean) : null)
  return { log, go: () => run({ github, context, core, db }) }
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

module.exports = { fake, P, green, answer, rows }
