// Who moved main since the live version (deploy.yml, before a build).
//
// The merge bot (github-actions[bot]) merges every pull request after its gates, and the automation's
// own commits (the weekly rebuild, the deploy check's revert) are pushed under the same name. Anyone
// else who changed main (a hand merge, a push, the agent with the owner's token) went past the
// gates. A commit's committer name can't tell: whoever pushes sets it, and every merge made through
// GitHub says "GitHub". GitHub's own record of each update of main (the repository activity) can.
//
// Such an update is always reported (a health issue). The build waits only if it changed the app:
// an edit of the docs or the agents' notes on github.com shouldn't hold back the next player's fix.
// It changed the app unless all its files are in NON_APP, the same list deploy.yml uses to decide
// whether there is anything to build (main-guard.test.cjs checks they match). If its files can't be
// read, it counts as changing the app.
//
// Run by deploy.yml: node .github/scripts/main-guard.cjs <live sha> <head sha>
// Writes "bypassed" (one line per update) and "hold=yes" to $GITHUB_OUTPUT. A failure to read the
// activity fails the run: nothing is built and the next run (the next merge, at the latest the
// six-hourly one) tries again.

const NON_APP = /^(docs\/|\.github\/|supabase\/|e2e\/|e2e-live\/|scripts\/(migrate[a-z.-]*|restore-backup|feedback-[a-z]+)\.mjs$|scripts\/local-db\.sh$|[^/]+\.md$|playwright[^/]*\.ts$|\.gitignore$)/
const BOT = 'github-actions[bot]'

// updates: activity entries ({ before, after, activity_type, actor: { login } }), newest first.
// inRange: the commits between the live version and main's head. filesOf(before, after): the files
// an update changed, or null if they can't be read.
function judge(updates, inRange, filesOf) {
  const bypassed = []
  let hold = false
  for (const u of updates) {
    if (!u.after || !inRange.has(u.after)) continue
    const who = u.actor?.login ?? 'unknown'
    if (who === BOT) continue
    const files = filesOf(u.before, u.after)
    const app = files === null || files.some((f) => !NON_APP.test(f))
    if (app) hold = true
    bypassed.push(`${u.after.slice(0, 7)} ${u.activity_type} by ${who}: ${app ? 'changes the app, not built' : 'no app files, built anyway'}`)
  }
  return { bypassed, hold }
}

module.exports = { judge, NON_APP, BOT }

if (require.main === module) {
  const { execFileSync } = require('node:child_process')
  const fs = require('node:fs')
  const [live, head] = process.argv.slice(2)
  const run = (cmd, args) => execFileSync(cmd, args, { encoding: 'utf8', maxBuffer: 1 << 26 })
  const inRange = new Set(run('git', ['rev-list', `${live}..${head}`]).split('\n').filter(Boolean))
  // The newest 100 updates of main; the live version is normally a few merges behind.
  const updates = JSON.parse(run('gh', ['api', `repos/${process.env.GITHUB_REPOSITORY}/activity?ref=refs/heads/main&per_page=100`]))
  const filesOf = (before, after) => {
    try {
      return run('git', ['diff', '--name-only', before, after]).split('\n').filter(Boolean)
    } catch {
      return null
    }
  }
  const { bypassed, hold } = judge(updates, inRange, filesOf)
  if (bypassed.length) console.log(`::warning::main changed outside the merge bot:\n${bypassed.join('\n')}`)
  else console.log(`every update of main since ${live.slice(0, 7)} came from the merge bot`)
  const out = process.env.GITHUB_OUTPUT
  if (out && bypassed.length) fs.appendFileSync(out, `bypassed<<EOT\n${bypassed.join('\n')}\nEOT\n`)
  if (out && hold) fs.appendFileSync(out, 'hold=yes\n')
}
