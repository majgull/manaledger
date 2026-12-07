// The weekly report's numbers (docs/agents/feedback-agent.md, step 8): how well the pipeline ran by
// itself, and how close it came to the free tiers it lives in (docs/decisions.md, "Free tiers now,
// the own stack later"). Prints a Markdown section; everything comes from GitHub and the app's public
// status functions, nothing about a user beyond their nickname.
//
//   node scripts/weekly-stats.mjs [--days 7]
//
// Answer times: from the issue (made seconds after the message) to the first reply in the app (an
// `<!-- ai -->` comment, or the question lane's "Answered in the app" note). "By hand": what the
// owner had to do outside the app (pull requests merged by a person rather than the merge bot).
import { execFile } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { promisify } from 'node:util'

const REPO = 'majgull/manaledger'
const BASE = 'https://your-project.supabase.co'
const BOTS = new Set(['github-actions[bot]', 'dependabot[bot]'])
const run = promisify(execFile)

// ---- Pure helpers (scripts/weekly-stats.test.mjs) -------------------------------------------------

/** When a feedback conversation got its first reply in the app, or null. */
export function firstAnswer(comments) {
  const c = comments.find((x) => /^\s*<!--\s*(ai|ki)\s*-->/i.test(x.body ?? '') || /^<!-- internal -->\nAnswered in the app/.test(x.body ?? ''))
  return c ? c.created_at : null
}

/** When the deploy check told them it is live, or null. */
export function liveAt(comments) {
  const c = comments.find((x) => /^\s*<!--\s*ai\s*-->\s*✅ (Die Änderung ist jetzt live|The change is live now)/.test(x.body ?? ''))
  return c ? c.created_at : null
}

export function quantile(values, q) {
  const v = [...values].sort((a, b) => a - b)
  if (!v.length) return null
  return v[Math.min(v.length - 1, Math.floor(q * v.length))]
}

/** "45 s", "12 min", "3.5 h", "2.1 d". */
export function duration(ms) {
  if (ms == null) return '–'
  if (ms < 60_000) return `${Math.round(ms / 1000)} s`
  if (ms < 3_600_000) return `${Math.round(ms / 60_000)} min`
  if (ms < 86_400_000) return `${(ms / 3_600_000).toFixed(1)} h`
  return `${(ms / 86_400_000).toFixed(1)} d`
}

/** The kind of a feedback issue from its labels. */
export function kindOf(labels) {
  const names = labels.map((l) => (typeof l === 'string' ? l : l.name))
  for (const k of ['bug', 'wish', 'question']) if (names.includes(k)) return k
  return null
}

/** Billed minutes of one job (GitHub rounds each job up to a whole minute). */
export function jobMinutes(job) {
  if (!job.started_at || !job.completed_at) return 0
  const ms = Date.parse(job.completed_at) - Date.parse(job.started_at)
  return ms > 0 ? Math.ceil(ms / 60_000) : 0
}

/** Home runners are named "home-…" (infra/runner); everything else is GitHub's (billed). */
export const onHomeRunner = (job) => /^home-/.test(job.runner_name ?? '')

// ---- Fetching --------------------------------------------------------------------------------------

async function api(path) {
  const { stdout } = await run('gh', ['api', path], { maxBuffer: 1 << 28 })
  return JSON.parse(stdout)
}

/** Every page of a list endpoint (or of `key` inside each page). */
async function all(path, key) {
  const out = []
  for (let page = 1; page < 50; page++) {
    const data = await api(`${path}${path.includes('?') ? '&' : '?'}per_page=100&page=${page}`)
    const items = key ? data[key] : data
    out.push(...items)
    if (items.length < 100) break
  }
  return out
}

/** At most `n` at once, so GitHub's rate limit and the runner stay calm. */
async function pool(items, n, fn) {
  const out = []
  for (let i = 0; i < items.length; i += n) out.push(...(await Promise.all(items.slice(i, i + n).map(fn))))
  return out
}

function anonKey() {
  const wf = readFileSync(fileURLToPath(new URL('../.github/workflows-reference/maintenance.yml', import.meta.url)), 'utf8')
  return /SUPABASE_KEY: (\S+)/.exec(wf)?.[1]
}

async function rpc(fn) {
  try {
    const key = anonKey()
    const r = await fetch(`${BASE}/rest/v1/rpc/${fn}`, {
      method: 'POST',
      headers: { apikey: key, Authorization: `Bearer ${key}`, 'Content-Type': 'application/json' },
      body: '{}',
      signal: AbortSignal.timeout(20_000),
    })
    return r.ok ? await r.json() : null
  } catch {
    return null
  }
}

// ---- The report ------------------------------------------------------------------------------------

async function main() {
  const days = Number(process.argv[process.argv.indexOf('--days') + 1]) || 7
  const since = new Date(Date.now() - days * 86_400_000)
  const iso = since.toISOString()
  const inWindow = (t) => t && Date.parse(t) >= since.getTime()
  const lines = [`## Autonomy and limits (last ${days} days)`, '']

  // Messages from the app (feedback issues), their first reply and when the change went live.
  const issues = (await all(`repos/${REPO}/issues?labels=feedback&state=all&since=${iso}`)).filter((i) => !i.pull_request && inWindow(i.created_at))
  const fromApp = issues.filter((i) => kindOf(i.labels) && !i.labels.some((l) => ['proposal', 'chat'].includes(l.name)))
  const withComments = await pool(fromApp, 8, async (i) => ({ i, comments: await all(`repos/${REPO}/issues/${i.number}/comments`) }))
  const rows = []
  for (const kind of ['question', 'bug', 'wish']) {
    const mine = withComments.filter((x) => kindOf(x.i.labels) === kind)
    const waits = mine.map((x) => firstAnswer(x.comments)).map((t, n) => (t ? Date.parse(t) - Date.parse(mine[n].i.created_at) : null))
    const answered = waits.filter((w) => w != null)
    const live = mine.map((x) => liveAt(x.comments)).map((t, n) => (t ? Date.parse(t) - Date.parse(mine[n].i.created_at) : null)).filter((w) => w != null)
    const owner = mine.filter((x) => x.i.labels.some((l) => l.name === 'owner')).length
    rows.push(`| ${kind} | ${mine.length}${owner ? ` (${owner} yours)` : ''} | ${answered.length} | ${duration(quantile(answered, 0.5))} / ${duration(quantile(answered, 0.9))} | ${live.length ? `${live.length}, median ${duration(quantile(live, 0.5))}` : '–'} |`)
  }
  const waiting = withComments.filter((x) => !firstAnswer(x.comments) && x.i.state === 'open')
  lines.push('| Messages | came in | answered | first answer, median / 90 % | live (message → live) |', '|---|---|---|---|---|', ...rows, '')
  if (waiting.length) lines.push(`Still without an answer: ${waiting.map((x) => `#${x.i.number}`).join(', ')}.`, '')

  // What the owner had to do outside the app, and what the automation asked of him.
  const prs = (await all(`repos/${REPO}/pulls?state=closed&sort=updated&direction=desc`)).filter((p) => inWindow(p.merged_at))
  const merged = await pool(prs, 8, (p) => api(`repos/${REPO}/pulls/${p.number}`))
  const byHand = merged.filter((p) => p.merged_by && !BOTS.has(p.merged_by.login))
  const asked = (await all(`repos/${REPO}/issues?labels=owner&state=all&since=${iso}`)).filter((i) => inWindow(i.created_at) && /^Decision:/i.test(i.title))
  const health = (await all(`repos/${REPO}/issues?labels=health&state=all&since=${iso}`)).filter((i) => inWindow(i.created_at))
  const closedBy = await pool(health.filter((h) => h.state === 'closed'), 8, (h) => api(`repos/${REPO}/issues/${h.number}`))
  // Workflows close what heals by itself; the rest was closed by a session or by the owner (both act as his account).
  const healthBySelf = closedBy.filter((h) => h.closed_by && BOTS.has(h.closed_by.login))
  lines.push(
    `**Your involvement:** ${asked.length} decision${asked.length === 1 ? '' : 's'} asked${asked.length ? ` (${asked.map((i) => `#${i.number}`).join(', ')})` : ''}; ` +
      `${byHand.length} of ${merged.length} pull requests merged by hand${byHand.length ? ` (${byHand.map((p) => `#${p.number}`).join(', ')})` : ''}; ` +
      `${health.length} health issue${health.length === 1 ? '' : 's'} opened, ${health.filter((h) => h.state === 'closed').length} closed` +
      ` (${healthBySelf.length} by the workflows themselves), ${health.filter((h) => h.state === 'open').length} still open${health.some((h) => h.state === 'open') ? ` (${health.filter((h) => h.state === 'open').map((h) => `#${h.number}`).join(', ')})` : ''}.`,
    '',
  )

  // GitHub Actions: failures, and minutes on GitHub's machines (2,000 free a month) vs the home runners.
  const runs = (await all(`repos/${REPO}/actions/runs?created=>=${iso.slice(0, 19)}Z`, 'workflow_runs')).filter((r) => r.status === 'completed')
  const jobs = (await pool(runs, 10, (r) => api(`repos/${REPO}/actions/runs/${r.id}/jobs?per_page=100`).then((d) => d.jobs).catch(() => []))).flat()
  const ghMin = jobs.filter((j) => !onHomeRunner(j)).reduce((s, j) => s + jobMinutes(j), 0)
  const homeMin = jobs.filter(onHomeRunner).reduce((s, j) => s + jobMinutes(j), 0)
  const failed = {}
  for (const r of runs.filter((r) => r.conclusion === 'failure')) failed[r.name] = (failed[r.name] ?? 0) + 1
  const failures = Object.entries(failed).sort((a, b) => b[1] - a[1]).map(([n, c]) => `${n} ${c}`).join(', ')

  // Vercel: production builds (deploy.yml's build job) and refused builds (100 deployments a day).
  const deployRuns = runs.filter((r) => r.path?.endsWith('deploy.yml'))
  const builds = jobs.filter((j) => j.name === 'build' && j.conclusion === 'success' && deployRuns.some((r) => r.id === j.run_id))
  const perDay = {}
  for (const b of builds) perDay[b.started_at.slice(0, 10)] = (perDay[b.started_at.slice(0, 10)] ?? 0) + 1
  const limited = runs.filter((r) => r.name === 'Deploy check' && r.conclusion === 'failure').length

  // Supabase and Claude: the app's public status functions.
  const storage = await rpc('storage_status')
  const pipe = await rpc('feedback_pipeline')
  lines.push(
    '| Free tier | used | limit |',
    '|---|---|---|',
    `| GitHub Actions on GitHub's machines | ${ghMin} min (home runners: ${homeMin} min) | 2,000 min a month (about ${Math.round((2000 * days) / 30)} for ${days} days) |`,
    `| Vercel production builds | ${builds.length}, busiest day ${Math.max(0, ...Object.values(perDay))} | 100 deployments a day with the previews; deploy.yml keeps 80 |`,
    `| Vercel refused or unchecked deploys | ${limited} failed deploy check${limited === 1 ? '' : 's'} | 0 |`,
    `| Supabase database | ${storage ? `${storage.db_mb} MB` : '? (not reachable from here)'} | ${storage ? `${storage.limit_mb} MB` : '500 MB'} |`,
    `| Claude wake-ups, last 24 h | ${pipe ? `${pipe.fires_24h} main, ${pipe.q_fires_24h ?? '?'} questions` : '?'} | ${pipe ? `${pipe.cap} main, ${pipe.q_cap ?? '?'} questions` : '10 main, 20 questions'}${pipe?.last_fire_status && pipe.last_fire_status >= 300 ? ` (last wake-up refused: ${pipe.last_fire_status})` : ''} |`,
    '',
    // GitHub lists at most 1,000 runs for a filtered query: then the numbers are a lower bound.
    `Workflow runs: ${runs.length >= 1000 ? 'over 1,000 (the minutes above count the newest 1,000)' : runs.length}, failed: ${failures || 'none'}.`,
  )
  console.log(lines.join('\n'))
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  main().catch((e) => {
    console.error(e.message)
    process.exit(1)
  })
}
