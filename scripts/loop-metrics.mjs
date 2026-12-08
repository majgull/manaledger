// How the feedback loop performed, measured from the repository's own history. Definitions, rules and
// limits: docs/metrics.md. Two steps:
//   collect: node scripts/loop-metrics.mjs --until 2026-12-07 [--cache <dir>] --records <file>
//            reads the issues, pull requests and test runs on GitHub and writes one anonymous record
//            per conversation, pull request and test run: dates, hours and yes/no only, no numbers,
//            nicknames or text.
//   analyse: node scripts/loop-metrics.mjs --from <records file> [--json <file>] > report.md
//            computes every figure from the records alone, so anyone with the records can check them.
// Without --from, both run one after the other. --until is the last day counted (default yesterday),
// so a re-run on the same history gives the same records. --cache keeps the GitHub responses.
import { execFileSync } from 'node:child_process'
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'

const arg = (name) => {
  const i = process.argv.indexOf(name)
  return i > 0 ? process.argv[i + 1] : undefined
}

// ---- collect ----------------------------------------------------------------------------------
function collect() {
  const REPO = process.env.METRICS_REPO ?? 'majgull/manaledger'
  const CACHE = arg('--cache')
  const UNTIL_DAY = arg('--until') ?? new Date(Date.now() - 86_400_000).toISOString().slice(0, 10)
  const UNTIL = Date.parse(UNTIL_DAY) + 86_400_000
  if (CACHE) mkdirSync(CACHE, { recursive: true })

  /** GET a list, every page (gh's --paginate can stop after the first page behind some proxies). */
  function all(path, pick = (x) => x) {
    const key = CACHE && join(CACHE, path.replace(/[^a-z0-9]+/gi, '_') + '.json')
    if (key && existsSync(key)) return JSON.parse(readFileSync(key, 'utf8'))
    const out = []
    for (let page = 1; ; page++) {
      const sep = path.includes('?') ? '&' : '?'
      const batch = pick(JSON.parse(execFileSync('gh', ['api', `${path}${sep}per_page=100&page=${page}`], { encoding: 'utf8', maxBuffer: 256 << 20 })))
      out.push(...batch)
      if (batch.length < 100) break
    }
    if (key) writeFileSync(key, JSON.stringify(out))
    return out
  }
  const before = (x) => Date.parse(x.created_at) < UNTIL
  const labels = (i) => i.labels.map((l) => (typeof l === 'string' ? l : l.name))
  const hours = (a, b) => (a && b ? Math.round(((Date.parse(b) - Date.parse(a)) / 3_600_000) * 100) / 100 : null)

  const issues = all(`repos/${REPO}/issues?state=all`).filter(before)
  const prs = all(`repos/${REPO}/pulls?state=all`).filter(before)
  const comments = (n) => all(`repos/${REPO}/issues/${n}/comments`).filter(before)

  // Conversations: issues labelled "feedback". The loop starts with the agent's first reply into the
  // app (`<!-- ai -->`); messages before it were answered by hand.
  const feedback = issues.filter((i) => !i.pull_request && labels(i).includes('feedback'))
  const BOT = 'github-actions[bot]'
  const LIVE = /^<!-- ai -->\s*✅/
  const isReply = (c) => (c.body ?? '').startsWith('<!-- ai -->') && !LIVE.test(c.body)
  const fromApp = (c) => c.user.login === BOT && (c.body ?? '').startsWith('<!-- app-message')
  const OWNER_SAYS = /^\*\*(.+?) \(the owner, in the app\):\*\*/m
  const commentsOf = new Map(feedback.map((i) => [i.number, comments(i.number)]))
  const start = [...commentsOf.values()].flat().filter(isReply).map((c) => c.created_at).sort()[0]
  // The owner's nicknames: the app marks his answers "(the owner, in the app)".
  const ownerNicks = new Set([...commentsOf.values()].flat().filter(fromApp).map((c) => OWNER_SAYS.exec(c.body)?.[1]).filter(Boolean))
  // Who started it, from its first line: "**Bug** from <nickname>, app version `…`".
  const HEAD = /^\*\*[^*]+\*\* (?:from|von) (.+?), (?:app version|App-Version) `/m
  const TEST_NOTE = /^<!-- internal -->Closed: the owner's test/m
  const decisions = issues.filter((i) => !i.pull_request && labels(i).includes('owner') && /^Decision:/.test(i.title))
  // A pull request belongs to a conversation when it says "Feedback: #n" or closes it ("Fixes #n").
  const prsFor = (n) => prs.filter((p) => new RegExp(`(Feedback:|\\b(?:[Cc]loses|[Ff]ixes|[Rr]esolves))\\s*#${n}\\b`).test(`${p.title}\n${p.body ?? ''}`))
  const KINDS = ['bug', 'wish', 'question', 'proposal']

  // Read by hand (docs/metrics.md, "A change that broke something"): of the bugs the automatic rule
  // flags (same screen, within 7 days of an earlier change going live), these came from that change.
  // Issue numbers of this repository: the later bug → the conversation whose change caused it.
  const FOLLOW_UPS = {
    213: 159, // the new "take it along" button sat too close to "send"
    149: 147, // the sheet still closed when a text selection ended outside it: the fix was incomplete
  }
  const causedLaterBug = new Set(Object.values(FOLLOW_UPS))
  const players = new Map() // nickname → "P1", "P2", … (in order of first message; never written out)
  const conversations = []
  const excluded = []
  for (const i of [...feedback].sort((a, b) => a.number - b.number)) {
    const l = labels(i)
    const nick = HEAD.exec(i.body ?? '')?.[1]
    const cs = commentsOf.get(i.number)
    const why =
      i.created_at < start ? 'before the first reply in the app (answered by hand)'
      : l.includes('report') || l.includes('evaluation') ? 'a report or evaluation the agent wrote'
      : l.includes('health') ? 'an alert from the automation'
      : /^(Testkonto|Nutzer-)/.test(nick ?? '') || /Live-Test|Testmeldung|bitte ignorieren/.test(i.title) || cs.some((c) => TEST_NOTE.test(c.body ?? '')) ? 'a test (test account, test title or closed as a test)'
      : null
    if (why) { excluded.push({ day: i.created_at.slice(0, 10), why }); continue }
    const group = l.includes('proposal') ? 'proposal' : l.includes('chat') ? 'chat' : l.includes('owner') || ownerNicks.has(nick) ? 'owner' : 'player'
    if (group === 'player' && !players.has(nick)) players.set(nick, `P${players.size + 1}`)
    const live = cs.filter((c) => c.user.login === BOT && LIVE.test(c.body ?? ''))
    const answers = cs.filter(fromApp)
    const linked = prsFor(i.number)
    conversations.push({
      group,
      player: group === 'player' ? players.get(nick) : null,
      kind: KINDS.find((k) => l.includes(k)) ?? null,
      day: i.created_at.slice(0, 10),
      // Hours since the period began (for "a new bug soon after"), and the screen it was sent from,
      // first part of the address only ("/decks/abc" → "deck").
      at: hours(start, i.created_at),
      area: /page `\/([a-z]*)/.exec(i.body ?? '')?.[1]?.replace(/s$/, '') || null,
      open: i.state === 'open',
      firstReplyHours: hours(i.created_at, cs.find(isReply)?.created_at),
      liveHours: hours(i.created_at, live[0]?.created_at),
      liveNotes: live.length,
      playerMessagesAfterLive: live[0] ? answers.filter((c) => !OWNER_SAYS.test(c.body) && c.created_at > live[0].created_at).length : 0,
      playerAnswered: answers.some((c) => !OWNER_SAYS.test(c.body)),
      ownerTookPart:
        answers.some((c) => OWNER_SAYS.test(c.body)) ||
        decisions.some((d) => new RegExp(`#${i.number}\\b`).test(d.body ?? '')) ||
        cs.some((c) => (c.body ?? '').startsWith('<!-- internal') && /\bowner\b[^.\n]{0,40}\b(decision|decided|approved|chose)\b/i.test(c.body)),
      mergedPRs: linked.filter((p) => p.merged_at).length,
      // Where the time goes: report → the agent's first pull request for it → the first one merged.
      firstPrHours: hours(i.created_at, linked.map((p) => p.created_at).sort()[0]),
      firstMergeHours: hours(i.created_at, linked.map((p) => p.merged_at).filter(Boolean).sort()[0]),
      causedLaterBug: causedLaterBug.has(i.number),
    })
  }

  // Test runs (the "Tests" workflow) and why each failed: the code (a type check, lint or test step
  // failed) or the machinery (no job started, a job failed before its steps, or a set-up, download or
  // wake-up step failed). A code failure that the same commit later passed is flaky.
  const workflow = all(`repos/${REPO}/actions/workflows`, (r) => r.workflows).find((w) => w.path === '.github/workflows/ci.yml')
  const runs = all(`repos/${REPO}/actions/workflows/${workflow.id}/runs`, (r) => r.workflow_runs).filter((r) => before(r) && r.created_at >= start)
  const CODE_STEP = /npm test|playwright test|tsc|oxlint|automerge\.test/
  const mins = (a, b) => (a && b ? (Date.parse(b) - Date.parse(a)) / 60_000 : 0)
  for (const r of runs) {
    // What a run costs: its wall time, its jobs, their job minutes (each job rounded up to a whole
    // minute, as GitHub bills them), how many of those ran on GitHub's machines (billed against the free
    // minutes) and how many on the home runner (infra/runner: label `manaledger`, runner name `home-…`).
    const jobs = all(`repos/${REPO}/actions/runs/${r.id}/jobs?filter=all`, (x) => x.jobs)
    const ran = jobs.filter((j) => j.started_at && j.completed_at && j.conclusion !== 'skipped')
    const onGithub = (j) => (j.runner_name ?? '').startsWith('GitHub Actions') || (j.labels ?? []).some((l) => /^ubuntu-/.test(l))
    const jm = (js) => js.reduce((a, j) => a + Math.ceil(mins(j.started_at, j.completed_at)), 0)
    const gh = ran.filter(onGithub)
    r.cost = {
      minutes: Math.round(mins(r.run_started_at, r.updated_at) * 10) / 10,
      jobs: ran.length,
      jobMinutes: jm(ran),
      githubMinutes: jm(gh),
      runner: !ran.length ? null : gh.length === ran.length ? 'github' : gh.length ? 'both' : 'home',
    }
    if (r.conclusion !== 'failure') { r.result = r.conclusion; continue }
    const steps = jobs.filter((j) => j.conclusion === 'failure').flatMap((j) => (j.steps ?? []).filter((s) => s.conclusion === 'failure').map((s) => s.name))
    r.result = steps.some((s) => CODE_STEP.test(s)) ? 'code' : 'machinery'
  }
  for (const r of runs) if (r.result === 'code' && runs.some((s) => s.head_sha === r.head_sha && s.conclusion === 'success' && s.created_at > r.created_at)) r.result = 'flaky'

  // Pull requests since the loop started: each with its test runs (on its branch between opening and
  // merging) and the merge bot's gates that held it back (its comments on the pull request).
  const GATES = {
    conflict: /can't be merged automatically|conflicts with main|Konflikt/,
    'tests-failing': /The tests for \w+ failed/,
    'needs-update': /Main changed workflow files/,
    'needs-pictures': /doesn't show the result yet/,
    'needs-ok': /hasn't answered on the issue/,
    'needs-owner': /waits for the owner's yes/,
  }
  const pullRequests = prs.filter((p) => p.created_at >= start).map((p) => {
    const mine = runs.filter((r) => r.head_branch === p.head.ref && r.created_at >= p.created_at && (!p.closed_at || r.created_at <= p.closed_at))
    const cs = comments(p.number)
    const bot = cs.filter((c) => /^🤖 Merge[- ]bot:/.test(c.body ?? ''))
    return {
      day: p.created_at.slice(0, 10),
      by: p.user.login === 'dependabot[bot]' ? 'dependabot' : 'claude',
      state: p.merged_at ? 'merged' : p.state,
      // Closed unmerged because a later pull request carried its branch (stacked branches).
      carried: !p.merged_at && p.state === 'closed' && /^(Carried by|Merged as part of) #\d+/.test(cs.at(-1)?.body ?? ''),
      revert: /^Revert\b/i.test(p.title),
      openHours: hours(p.created_at, p.merged_at ?? p.closed_at),
      runs: Object.fromEntries(['success', 'code', 'flaky', 'machinery'].map((k) => [k, mine.filter((r) => r.result === k).length])),
      gates: Object.keys(GATES).filter((g) => bot.some((c) => GATES[g].test(c.body))),
    }
  })

  return {
    source: REPO,
    from: start.slice(0, 10),
    until: UNTIL_DAY,
    collected: 'node scripts/loop-metrics.mjs --until ' + UNTIL_DAY,
    conversations,
    excluded,
    decisionsAskedOfOwner: decisions.filter((d) => d.created_at >= start).length,
    pullRequests,
    testRuns: runs.map((r) => ({ day: r.created_at.slice(0, 10), event: r.event, result: r.result, ...r.cost })),
  }
}

// ---- analyse ----------------------------------------------------------------------------------
const quantile = (xs, q) => {
  if (!xs.length) return null
  const s = [...xs].sort((a, b) => a - b)
  const pos = (s.length - 1) * q
  const lo = Math.floor(pos)
  return s[lo] + (s[Math.min(lo + 1, s.length - 1)] - s[lo]) * (pos - lo)
}
let seed = 20261208 // fixed, so the intervals are the same on every run
const rand = () => (seed = (seed * 1664525 + 1013904223) % 4294967296) / 4294967296
/** Percentile bootstrap 95% interval of the median, 10,000 resamples; none below 5 values. */
function bootstrap(xs) {
  if (xs.length < 5) return [null, null]
  const stats = []
  for (let b = 0; b < 10_000; b++) stats.push(quantile(Array.from(xs, () => xs[Math.floor(rand() * xs.length)]), 0.5))
  return [quantile(stats, 0.025), quantile(stats, 0.975)]
}
/** Wilson 95% interval of a proportion k/n. */
function wilson(k, n) {
  if (!n) return [null, null]
  const z = 1.96
  const p = k / n
  const d = 1 + (z * z) / n
  const c = p + (z * z) / (2 * n)
  const m = z * Math.sqrt((p * (1 - p)) / n + (z * z) / (4 * n * n))
  return [Math.max(0, (c - m) / d), Math.min(1, (c + m) / d)]
}
const round = (x, d = 2) => (x == null ? null : Math.round(x * 10 ** d) / 10 ** d)
const times = (xs) => ({ n: xs.length, median: round(quantile(xs, 0.5)), medianCI: bootstrap(xs).map((x) => round(x)), p75: round(quantile(xs, 0.75)), max: round(xs.length ? Math.max(...xs) : null) })
const share = (k, n) => ({ k, n, p: n ? round(k / n, 3) : null, ci: wilson(k, n).map((x) => round(x, 3)) })
const tally = (xs) => xs.reduce((o, x) => ((o[x] = (o[x] ?? 0) + 1), o), {})

function group(cs, { owner = true, replies = true } = {}) {
  const closed = cs.filter((c) => !c.open)
  const live = cs.filter((c) => c.liveHours != null)
  return {
    n: cs.length,
    open: cs.length - closed.length,
    byKind: tally(cs.map((c) => c.kind ?? 'none')),
    ...(replies && { firstReplyHours: times(cs.map((c) => c.firstReplyHours).filter((x) => x != null)), noReplyYet: cs.filter((c) => c.firstReplyHours == null).length }),
    liveHours: times(live.map((c) => c.liveHours)),
    // The times are two clusters, not one spread: how many were within an hour and how many over 12 hours.
    split: {
      replyWithinHour: cs.filter((c) => c.firstReplyHours != null && c.firstReplyHours < 1).length,
      replyOver12h: cs.filter((c) => c.firstReplyHours != null && c.firstReplyHours > 12).length,
      liveWithinHour: live.filter((c) => c.liveHours < 1).length,
      liveOver12h: live.filter((c) => c.liveHours > 12).length,
    },
    // The stages on the way to "live", for conversations that got a merged pull request: hours from
    // the message to the first pull request opened for it, and to the first one merged.
    firstPrHours: times(cs.map((c) => c.firstPrHours).filter((x) => x != null)),
    firstMergeHours: times(cs.map((c) => c.firstMergeHours).filter((x) => x != null)),
    outcome: { live: live.length, closedWithoutChange: closed.filter((c) => !c.mergedPRs && c.liveHours == null).length, openNotLive: cs.filter((c) => c.open && c.liveHours == null).length },
    ...(owner && { closedWithoutOwner: share(closed.filter((c) => !c.ownerTookPart).length, closed.length) }),
    mergedPRsPerChanged: times(cs.filter((c) => c.mergedPRs).map((c) => c.mergedPRs)),
    liveMoreThanOnce: share(live.filter((c) => c.liveNotes > 1).length, live.length),
    wroteAgainAfterLive: share(live.filter((c) => c.playerMessagesAfterLive > 0).length, live.length),
  }
}

function analyse(r) {
  const of = (g) => r.conversations.filter((c) => c.group === g)
  const players = of('player')
  const claudeMerged = r.pullRequests.filter((p) => p.by === 'claude' && p.state === 'merged')
  const tested = claudeMerged.filter((p) => p.runs.success > 0)
  const twoDays = new Date(Date.parse(r.from) + 86_400_000).toISOString().slice(0, 10)
  return {
    period: { from: r.from, until: r.until },
    conversations: {
      players: { people: new Set(players.map((c) => c.player)).size, perPerson: Object.values(tally(players.map((c) => c.player))).sort((a, b) => b - a), ...group(players) },
      owner: group(of('owner'), { owner: false }),
      forwardedChats: group(of('chat'), { replies: false, owner: false }),
      proposals: { ...group(of('proposal'), { replies: false }), playerAnswered: share(of('proposal').filter((c) => c.playerAnswered).length, of('proposal').length) },
      excluded: tally(r.excluded.map((x) => x.why)),
    },
    // A bug reported on the same screen within 7 days after a change went live (from anyone). The
    // screens are coarse, so this over-counts: read it as an upper bound on changes that broke something.
    bugSoonAfterLive: (() => {
      const live = r.conversations.filter((c) => c.liveHours != null && c.area && c.group !== 'proposal')
      const followed = live.filter((c) => r.conversations.some((d) => d.kind === 'bug' && d.area === c.area && d.at > c.at + c.liveHours && d.at <= c.at + c.liveHours + 168))
      return share(followed.length, live.length)
    })(),
    causedLaterBug: (() => {
      const live = r.conversations.filter((c) => c.liveHours != null && c.group !== 'proposal')
      return share(live.filter((c) => c.causedLaterBug).length, live.length)
    })(),
    pullRequests: {
      opened: r.pullRequests.length,
      byDependabot: r.pullRequests.filter((p) => p.by === 'dependabot').length,
      claudeMerged: claudeMerged.length,
      // The first two days, when the loop itself was being built: most pull requests and test runs.
      mergedFirstTwoDays: claudeMerged.filter((p) => p.day <= twoDays).length,
      claudeClosedUnmerged: r.pullRequests.filter((p) => p.by === 'claude' && p.state === 'closed').length,
      claudeOpen: r.pullRequests.filter((p) => p.by === 'claude' && p.state === 'open').length,
      mergedWithGreenRun: tested.length,
      testsCaughtSomething: share(tested.filter((p) => p.runs.code > 0).length, tested.length),
      hitFlakyTest: share(tested.filter((p) => p.runs.flaky > 0).length, tested.length),
      claudeClosedCarried: r.pullRequests.filter((p) => p.by === 'claude' && p.carried).length,
      revertsMerged: claudeMerged.filter((p) => p.revert).length,
      heldBackBy: Object.fromEntries(Object.entries(tally(r.pullRequests.flatMap((p) => p.gates))).map(([g, n]) => [g, { n, mergedLater: r.pullRequests.filter((p) => p.gates.includes(g) && p.state === 'merged').length }])),
    },
    // Where the time goes for bugs that went live, split by whether the agent answered within an hour
    // (it was running) or later (it hadn't started: rounds, plan limits, a stop). Stages per bug: report
    // to first pull request, that to its merge, merge to the live note; all groups but proposals.
    bugStages: (() => {
      const bugs = r.conversations.filter((c) => c.kind === 'bug' && c.group !== 'proposal' && c.liveHours != null && c.firstMergeHours != null)
      const quick = bugs.filter((c) => c.firstReplyHours != null && c.firstReplyHours < 1)
      const later = bugs.filter((c) => !quick.includes(c))
      const who = (cs) => tally(cs.map((c) => (c.group === 'player' ? `player ${c.player}` : c.group)))
      const span = (cs) => [cs.map((c) => c.day).sort()[0] ?? null, cs.map((c) => c.day).sort().at(-1) ?? null]
      return {
        quick: {
          n: quick.length,
          who: who(quick),
          days: span(quick),
          toPr: times(quick.map((c) => c.firstPrHours)),
          prToMerge: times(quick.map((c) => c.firstMergeHours - c.firstPrHours)),
          mergeToLive: times(quick.map((c) => c.liveHours - c.firstMergeHours)),
          live: times(quick.map((c) => c.liveHours)),
        },
        later: { n: later.length, who: who(later), days: span(later), firstReply: times(later.map((c) => c.firstReplyHours).filter((x) => x != null)), live: times(later.map((c) => c.liveHours)) },
      }
    })(),
    // Hours each merged pull request was open, from opening to merging (tests, gates and waiting included).
    openHoursMerged: times(claudeMerged.map((p) => p.openHours).filter((x) => x != null)),
    testRuns: (() => {
      const t = r.testRuns
      const ran = t.filter((x) => x.jobs > 0)
      const sum = (xs, f) => xs.reduce((a, x) => a + (x[f] ?? 0), 0)
      const days = Object.entries(tally(t.map((x) => x.day)))
      const peak = days.sort((a, b) => b[1] - a[1])[0]
      return {
        n: t.length,
        byResult: tally(t.map((x) => x.result)),
        byRunner: tally(t.map((x) => x.runner ?? 'no job ran')),
        // Wall minutes of a run that finished green (what the merge waits for), in hours for times().
        greenRunHours: times(t.filter((x) => x.result === 'success' && x.jobs > 1).map((x) => x.minutes / 60)),
        jobMinutes: sum(ran, 'jobMinutes'),
        githubMinutes: sum(ran, 'githubMinutes'),
        githubMinutesByDay: Object.fromEntries(Object.entries(t.reduce((o, x) => ((o[x.day] = (o[x.day] ?? 0) + (x.githubMinutes ?? 0)), o), {})).filter(([, v]) => v > 0).sort()),
        lastGithubDay: t.filter((x) => x.githubMinutes > 0).map((x) => x.day).sort().at(-1) ?? null,
        busiestDay: peak ? { day: peak[0], runs: peak[1] } : null,
        daysWithRuns: days.length,
        firstTwoDays: t.filter((x) => x.day <= twoDays).length,
      }
    })(),
    decisionsAskedOfOwner: r.decisionsAskedOfOwner,
  }
}

// ---- report -----------------------------------------------------------------------------------
function report(m) {
  const h = (x) => (x == null ? '–' : x < 1 ? `${Math.round(x * 60)} min` : x < 48 ? `${x.toFixed(1)} h` : `${(x / 24).toFixed(1)} d`)
  const ci = (a) => (a[0] == null ? 'too few for an interval' : `95 % CI ${h(a[0])}–${h(a[1])}`)
  const t = (x) => (x.n ? `median ${h(x.median)} (${ci(x.medianCI)}), 75th percentile ${h(x.p75)}, longest ${h(x.max)}; n = ${x.n}` : 'none')
  const pc = (s) => (s.n ? `${s.k} of ${s.n} (${Math.round(s.p * 100)} %, 95 % CI ${Math.round(s.ci[0] * 100)}–${Math.round(s.ci[1] * 100)} %)` : 'none')
  const kinds = (k) => Object.entries(k).map(([a, b]) => `${b} ${a}`).join(', ')
  const block = (title, s) => [
    `### ${title}: ${s.n} (${kinds(s.byKind)}; ${s.open} open)`,
    '',
    s.firstReplyHours && `- First reply: ${t(s.firstReplyHours)}. No reply yet: ${s.noReplyYet}. Within an hour: ${s.split.replyWithinHour}; over 12 hours: ${s.split.replyOver12h}.`,
    `- Report to "live": ${t(s.liveHours)}. Within an hour: ${s.split.liveWithinHour}; over 12 hours: ${s.split.liveOver12h}.`,
    s.firstPrHours.n && `- Report to the first pull request: ${t(s.firstPrHours)}. To the first merge: ${t(s.firstMergeHours)}.`,
    `- Outcome: ${s.outcome.live} live, ${s.outcome.closedWithoutChange} closed without a change (answered, not needed or declined), ${s.outcome.openNotLive} open and not live.`,
    s.closedWithoutOwner && `- Closed without the owner taking part: ${pc(s.closedWithoutOwner)}.`,
    `- Merged pull requests per conversation that got one: ${s.mergedPRsPerChanged.n ? `median ${s.mergedPRsPerChanged.median}, most ${s.mergedPRsPerChanged.max}` : 'none'}.`,
    `- Went live more than once (a second fix): ${pc(s.liveMoreThanOnce)}. The player wrote again after "live" (any message, thanks included): ${pc(s.wroteAgainAfterLive)}.`,
    s.playerAnswered && `- A player answered the proposal: ${pc(s.playerAnswered)}.`,
    '',
  ].filter((x) => x !== undefined && x !== false).join('\n')
  const c = m.conversations
  const p = m.pullRequests
  return `# Loop metrics, ${m.period.from} to ${m.period.until}

Computed by \`node scripts/loop-metrics.mjs --from metrics/loop-records.json\`. Definitions and limits: docs/metrics.md.

## Conversations

${block(`Started by players (${c.players.people} people: ${c.players.perPerson.join(' and ')} conversations)`, c.players)}
${block("The owner's own (he uses the app too)", c.owner)}
${block('Forwarded by the owner from a chat', c.forwardedChats)}
${block('Proposals the agent opened', c.proposals)}
A bug reported on the same screen within 7 days after a change went live (an upper bound: the screens are coarse): ${pc(m.bugSoonAfterLive)}. Of those, read by hand, the later bug came from that change: ${pc(m.causedLaterBug)} of all changes that went live.

**Where the time goes, for bugs that went live** (all groups but proposals). Answered within an hour: ${m.bugStages.quick.n} (${kinds(m.bugStages.quick.who)}; ${m.bugStages.quick.days.join(' to ')}); report to "live" ${t(m.bugStages.quick.live)}. Their stages: report to the first pull request ${t(m.bugStages.quick.toPr)}; to its merge ${t(m.bugStages.quick.prToMerge)}; merge to "live" ${t(m.bugStages.quick.mergeToLive)}. Answered later or forwarded by hand: ${m.bugStages.later.n} (${kinds(m.bugStages.later.who)}; ${m.bugStages.later.days.join(' to ')}); report to "live" ${t(m.bugStages.later.live)}.

Not counted: ${Object.entries(c.excluded).map(([k, v]) => `${v} ${k}`).join('; ')}.

## Pull requests and tests

- Opened since the loop started: ${p.opened} (${p.byDependabot} by Dependabot). Written with Claude Code (the scheduled agent or the owner's own sessions): ${p.claudeMerged} merged, ${p.claudeClosedUnmerged} closed without merging (${p.claudeClosedCarried} of them carried into a later one: stacked branches), ${p.claudeOpen} open; ${p.revertsMerged} merged reverts.
- Merged with a green test run: ${p.mergedWithGreenRun} of ${p.claudeMerged}. ("Merged reverts" counts revert pull requests; the deploy check's own automatic reverts in its first days aren't pull requests and aren't counted here: docs/decisions.md, 1 Nov.) Of those, the tests failed on the code at least once before (they caught something): ${pc(p.testsCaughtSomething)}. Hit a flaky test: ${pc(p.hitFlakyTest)}.
- On the first two days, when the loop itself was being built: ${p.mergedFirstTwoDays} of the ${p.claudeMerged} merged pull requests and ${m.testRuns.firstTwoDays} of the ${m.testRuns.n} test runs.
- Pull requests open from opening to merging: ${t(m.openHoursMerged)}.
- Test runs: ${m.testRuns.n} (${kinds(m.testRuns.byResult)}) on ${m.testRuns.daysWithRuns} days; the busiest, ${m.testRuns.busiestDay?.day}, had ${m.testRuns.busiestDay?.runs}. Where their jobs ran: ${kinds(m.testRuns.byRunner)}.
- A green run (the full suite) took ${t(m.testRuns.greenRunHours)}.
- Job minutes (each job rounded up to a minute): ${m.testRuns.jobMinutes}, of them on GitHub's machines (billed against the free minutes) ${m.testRuns.githubMinutes} (${Object.entries(m.testRuns.githubMinutesByDay).map(([d, v]) => `${d}: ${v}`).join(', ')}); none after ${m.testRuns.lastGithubDay}, the rest on the home runner.
- Pull requests a gate held back at least once, and how many of them merged later ("tests-failing" counts failures of the machinery too, mostly 1–2 Nov, so it is larger than "caught something"): ${Object.entries(p.heldBackBy).map(([g, v]) => `${g} ${v.n} (${v.mergedLater} merged)`).join(', ')}.
- Decisions asked of the owner as an issue: ${m.decisionsAskedOfOwner}.
`
}

const records = arg('--from') ? JSON.parse(readFileSync(arg('--from'), 'utf8')) : collect()
if (arg('--records')) writeFileSync(arg('--records'), JSON.stringify(records, null, 1) + '\n')
const metrics = analyse(records)
if (arg('--json')) writeFileSync(arg('--json'), JSON.stringify(metrics, null, 2) + '\n')
process.stdout.write(report(metrics))
