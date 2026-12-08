// Offline test of main-guard.cjs (who moved main): node .github/scripts/main-guard.test.cjs
const assert = require('node:assert')
const fs = require('node:fs')
const path = require('node:path')
const { judge, NON_APP } = require('./main-guard.cjs')

const sha = (c) => c.repeat(40)
const upd = (after, who, type = 'pr_merge', before = sha('0')) => ({ before, after: sha(after), activity_type: type, actor: { login: who } })
const range = new Set(['a', 'b', 'c', 'd'].map(sha))
const files = { [sha('a')]: ['src/pages/Scan.tsx'], [sha('b')]: ['docs/agents/ideas-agent.md'], [sha('c')]: ['.github/workflows/deploy.yml'], [sha('d')]: ['src/lib/store.ts', 'docs/x.md'] }
const filesOf = (_, after) => files[after] ?? null
const cases = [
  ['merge bot merges and the weekly rebuild: built, nothing reported', [upd('a', 'github-actions[bot]'), upd('b', 'github-actions[bot]', 'push')], { n: 0, hold: false }],
  ['the owner edits a doc on github.com: reported, still built', [upd('b', 'majgull', 'push'), upd('a', 'github-actions[bot]')], { n: 1, hold: false }],
  ['a workflow changed outside the bot: reported, nothing to hold (no app files)', [upd('c', 'majgull', 'push')], { n: 1, hold: false }],
  ['a pull request merged by hand (or by the agent with the owner\'s token) that changes the app: held', [upd('a', 'majgull')], { n: 1, hold: true }],
  ['app and docs in one hand merge: held', [upd('d', 'majgull')], { n: 1, hold: true }],
  ['an update already live (outside the range) is ignored', [upd('f', 'majgull')], { n: 0, hold: false }],
  ['files that can\'t be read count as the app: held', [upd('b', 'majgull', 'push')], { n: 1, hold: true, filesOf: () => null }],
  ['a force push by someone else that changes the app: held', [upd('a', 'majgull', 'force_push')], { n: 1, hold: true }],
]
let failed = 0
for (const [name, updates, want] of cases) {
  const got = judge(updates, range, want.filesOf ?? filesOf)
  try {
    assert.equal(got.bypassed.length, want.n)
    assert.equal(got.hold, want.hold)
  } catch {
    failed++
    console.log(`✗ ${name}: got ${JSON.stringify(got)}`)
  }
}

// deploy.yml's list of files that aren't the app must be the same as main-guard's.
// (In the public copy the workflows are in workflows-reference/.)
const ymlPath = ['workflows', 'workflows-reference'].map((d) => path.join(__dirname, `../${d}/deploy.yml`)).find((f) => fs.existsSync(f))
const yml = fs.readFileSync(ymlPath, 'utf8')
const m = yml.match(/grep -v -E '(\^\(docs\/[^']*)'/)
assert.ok(m, 'deploy.yml: the non-app file list was not found')
if (m[1] !== NON_APP.source.replaceAll('\\/', '/')) {
  failed++
  console.log(`✗ deploy.yml's non-app list differs from main-guard.cjs:\n  ${m[1]}\n  ${NON_APP.source}`)
}

if (failed) process.exit(1)
console.log(`main guard: all ${cases.length} cases and the file list as expected`)
