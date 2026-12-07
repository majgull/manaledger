// For the feedback agent: attach a picture (an "after" screenshot of a fix, a step of a flow) or a
// clickable sketch (scripts/storyboard.mjs) to a feedback issue, so the app can show it in the reply.
// Posts it as collapsed internal comments, then prints the mark to put into the reply text:
//   node scripts/feedback-attach.mjs <issue number> <picture.jpg|png|sketch.html> [name] [--caption "Schritt 1"]
//   → [[image:after-1730471234.jpg]]  /  [[sketch:a.html|Variante A]]
// In the reply, [[image:before]] shows the user's own screenshot from the report next to it.
// Keep pictures small (a phone-sized JPEG, quality ~75): the app keeps at most ~600 KB per file.
import { execFileSync } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { extname } from 'node:path'

const args = process.argv.slice(2)
const at = args.indexOf('--caption')
const caption = at >= 0 ? args.splice(at, 2)[1]?.replace(/[|\]\[]/g, ' ').trim() : ''
const [issueArg, file, nameArg] = args
const issue = Number(issueArg)
if (!issue || !file) throw new Error('usage: node scripts/feedback-attach.mjs <issue number> <picture.jpg|png|sketch.html> [name] [--caption "…"]')
const kind = extname(file).toLowerCase()
const ext = kind === '.html' || kind === '.htm' ? 'html' : kind === '.png' ? 'png' : 'jpg'
const name = (nameArg ?? (ext === 'html' ? `sketch-${Math.floor(Date.now() / 1000)}` : `after-${Math.floor(Date.now() / 1000)}`)).toLowerCase().replace(/[^a-z0-9._-]/g, '-').replace(/\.(jpe?g|png|html?)$/, '') + '.' + ext
const b64 = readFileSync(file).toString('base64')
if (b64.length > 880_000) throw new Error(`too big (${Math.round(b64.length / 1000)} KB as text): use a JPEG with lower quality, a smaller viewport, or fewer steps in a sketch`)
const n = Math.ceil(b64.length / 60_000)
for (let i = 0; i < n; i++) {
  const body = `<!-- internal feedback-file ${name} ${i + 1}/${n} -->\n<details><summary>${ext === 'html' ? 'Sketch' : 'Picture'} for the app: ${name} (${i + 1}/${n})</summary>\n\n\`\`\`\n${b64.slice(i * 60_000, (i + 1) * 60_000)}\n\`\`\`\n</details>`
  execFileSync('gh', ['api', '-X', 'POST', `repos/majgull/manaledger/issues/${issue}/comments`, '-F', 'body=@-'], { input: body, stdio: ['pipe', 'ignore', 'inherit'] })
}
console.log(`[[${ext === 'html' ? 'sketch' : 'image'}:${name}${caption ? `|${caption}` : ''}]]`)
