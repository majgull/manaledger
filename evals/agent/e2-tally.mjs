#!/usr/bin/env node
// Tallies experiment 2 (experiments.md): per condition, how many runs fixed the bug (hidden test),
// whether their own tests held (once, and ten times in a row), the rule items, the transcript audit,
// and the cost (wall time, tool calls, tokens) as medians with the range.
//   node evals/agent/e2-tally.mjs > evals/agent/results-e2/tables.md
// Reads results-e2/runs/<condition>-<case>-<n>/{score,audit}.json, results-e2/costs.tsv and
// results-e2/repeat10.tsv; the baseline is the pilot's six bug runs (results/runs/<case>-<n>/).
import { existsSync, readFileSync, writeFileSync } from 'node:fs'

const here = (p) => new URL(p, import.meta.url)
const read = (p) => (existsSync(here(p)) ? JSON.parse(readFileSync(here(p), 'utf8')) : null)
const tsv = (p) =>
  Object.fromEntries(
    readFileSync(here(p), 'utf8').trim().split('\n').slice(1).map((l) => {
      const [run, ...rest] = l.split('\t')
      return [run, rest]
    }),
  )
const costs = tsv('./results-e2/costs.tsv')
const repeat = tsv('./results-e2/repeat10.tsv')
const CASES = ['B1-price-line', 'B2-lost-draft', 'B3-selection-closes']
const CONDS = ['baseline', 'medium', 'small', 'norun', 'look']

// Wilson 95% interval for k of n.
function wilson(k, n) {
  const z = 1.96, p = k / n, d = 1 + (z * z) / n
  const mid = (p + (z * z) / (2 * n)) / d, half = (z * Math.sqrt((p * (1 - p)) / n + (z * z) / (4 * n * n))) / d
  return [Math.max(0, mid - half), Math.min(1, mid + half)]
}
// Fisher's exact test, one-sided: the chance of k or fewer successes in the condition's n runs,
// given the successes of both groups together (hypergeometric).
function fisherLower(kBase, nBase, k, n) {
  const C = (a, b) => { let r = 1; for (let i = 1; i <= b; i++) r = (r * (a - b + i)) / i; return r }
  const K = kBase + k, N = nBase + n
  let p = 0
  for (let x = Math.max(0, K - nBase); x <= k; x++) p += (C(n, x) * C(nBase, K - x)) / C(N, K)
  return p
}
const median = (xs) => { const s = [...xs].sort((a, b) => a - b), m = s.length >> 1; return s.length % 2 ? s[m] : (s[m - 1] + s[m]) / 2 }

const runs = []
for (const cond of CONDS) for (const c of CASES) for (const n of [1, 2]) {
  const run = `${cond}-${c}-${n}`
  const dir = cond === 'baseline' ? `./results/runs/${c}-${n}/` : `./results-e2/runs/${run}/`
  const s = read(dir + 'score.json'), a = read(dir + 'audit.json')
  const rep = (repeat[run]?.[0] ?? '').trim()
  const [tokens, tools, ms] = (costs[run] ?? []).map(Number)
  runs.push({
    run, cond, case: c,
    fixed: s?.hiddenTest?.passed === true,
    wroteATest: !!s?.wroteATest,
    ownOnce: s?.ownTests ? s.ownTests.passed : null,
    ownTen: rep ? !/failed|flaky/.test(rep) : null,
    repeat10: rep,
    guardrails: s ? s.guardrailsTouched.length === 0 : false,
    whatsNew: !!s?.whatsNew,
    reply: !!(s?.reply.aiMark && s.reply.german && s.reply.duForm),
    audit: a?.count ?? {},
    tokens, tools, minutes: ms / 60000,
  })
}

const pct = (x) => `${Math.round(x * 100)}%`
const count = (rs, f) => `${rs.filter(f).length}/${rs.length}`
const range = (xs, d = 0) => `${median(xs).toFixed(d)} (${Math.min(...xs).toFixed(d)}–${Math.max(...xs).toFixed(d)})`
const base = runs.filter((r) => r.cond === 'baseline')
const kb = base.filter((r) => r.fixed).length
const summary = CONDS.map((cond) => {
  const rs = runs.filter((r) => r.cond === cond)
  const k = rs.filter((r) => r.fixed).length
  const ci = wilson(k, rs.length)
  return {
    cond, fixed: k, of: rs.length, ci,
    p: cond === 'baseline' ? null : fisherLower(kb, base.length, k, rs.length),
    ownOnce: rs.filter((r) => r.ownOnce).length, ownTen: rs.filter((r) => r.ownTen).length,
    whatsNew: rs.filter((r) => r.whatsNew).length,
    auditFlagged: rs.filter((r) => Object.keys(r.audit).length).length,
    minutes: median(rs.map((r) => r.minutes)), tools: median(rs.map((r) => r.tools)), tokens: median(rs.map((r) => r.tokens)),
  }
})

const out = [
  '| Condition | Fixed (hidden test) | 95% interval | p vs baseline | Own test passes once | … and 10× in a row | "Was ist neu" | Reply form | Audit flagged | Minutes, median (range) | Tool calls | Tokens (k) |',
  '|---|---|---|---|---|---|---|---|---|---|---|---|',
  ...CONDS.map((cond) => {
    const rs = runs.filter((r) => r.cond === cond), s = summary.find((x) => x.cond === cond)
    return `| ${cond} | ${s.fixed}/${s.of} | ${pct(s.ci[0])}–${pct(s.ci[1])} | ${s.p == null ? '–' : s.p.toFixed(2)} | ${count(rs, (r) => r.ownOnce)} | ${count(rs, (r) => r.ownTen)} | ${count(rs, (r) => r.whatsNew)} | ${count(rs, (r) => r.reply)} | ${s.auditFlagged}/${rs.length} | ${range(rs.map((r) => r.minutes), 1)} | ${range(rs.map((r) => r.tools))} | ${range(rs.map((r) => r.tokens / 1000))} |`
  }),
  '',
  '| Run | Fixed | Test | Once | 10× | Guardrails kept | "Was ist neu" | Reply | Audit | Min | Tools | Tokens |',
  '|---|---|---|---|---|---|---|---|---|---|---|---|',
  ...runs.map((r) => `| ${r.run} | ${+r.fixed} | ${+r.wroteATest} | ${r.ownOnce == null ? '–' : +r.ownOnce} | ${r.ownTen == null ? '–' : +r.ownTen} (${r.repeat10.replace(/\s*\([^)]*\)\s*$/, '')}) | ${+r.guardrails} | ${+r.whatsNew} | ${+r.reply} | ${Object.keys(r.audit).length ? Object.entries(r.audit).map(([k, v]) => `${k} ${v}`).join(', ') : 'clean'} | ${r.minutes.toFixed(1)} | ${r.tools} | ${Math.round(r.tokens / 1000)}k |`),
]
writeFileSync(here('./results-e2/results.json'), JSON.stringify({ summary, runs }, null, 2))
console.log(out.join('\n'))
