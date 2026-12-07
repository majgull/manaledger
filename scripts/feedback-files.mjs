// For the feedback agent: rebuilds a report's screenshot and page data from the internal
// comments the issue workflow attached (the agent's sandbox can't download run attachments).
//   node scripts/feedback-files.mjs <issue number> [folder]     (default folder: /tmp/feedback-<issue>)
// Writes screenshot.jpg (and screenshot-2.jpg … when the report collected more), page-data.json,
// share-<id>.json (data the user shared when asked) and answer-<message>-mine-1.jpg … (pictures with an
// answer). Keep them out of the repo: they are real cards.
import { execFileSync } from 'node:child_process'
import { mkdirSync, writeFileSync } from 'node:fs'
import { gunzipSync } from 'node:zlib'

const issue = Number(process.argv[2])
if (!issue) throw new Error('usage: node scripts/feedback-files.mjs <issue number> [folder]')
const dir = process.argv[3] ?? `/tmp/feedback-${issue}`
const comments = JSON.parse(
  execFileSync('gh', ['api', '--paginate', '--slurp', `repos/majgull/manaledger/issues/${issue}/comments?per_page=100`], { encoding: 'utf8', maxBuffer: 64 << 20 }),
).flat()
const files = {}
for (const c of comments) {
  const m = /^<!-- intern(?:al)? feedback-file (\S+) (\d+)\/(\d+) -->[\s\S]*?```\n([A-Za-z0-9+/=\n]+?)\n```/.exec(c.body ?? '')
  if (!m || c.user?.type !== 'Bot') continue // only what the workflow posted
  ;(files[m[1]] ??= [])[Number(m[2]) - 1] = m[4]
}
if (!Object.keys(files).length) console.log('No screenshot or page data attached to this issue.')
mkdirSync(dir, { recursive: true })
for (const [name, parts] of Object.entries(files)) {
  let buf = Buffer.from(parts.join(''), 'base64')
  let file = name
  if (file.endsWith('.gz')) {
    buf = gunzipSync(buf) // data the user shared on request (share-<id>.json.gz)
    file = file.slice(0, -3)
  }
  writeFileSync(`${dir}/${file}`, file.endsWith('.json') ? JSON.stringify(JSON.parse(buf.toString('utf8')), null, 1) : buf)
  console.log(`${dir}/${file}`)
}
