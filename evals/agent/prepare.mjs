// A workspace for one run of the agent on one case (evals/agent/README.md): the repository as it was at
// the case's base commit, without its history (so later commits, the fix among them, can't be read),
// as a fresh git repository with one commit, dependencies installed.
//   node evals/agent/prepare.mjs <case id> <empty dir> [--at <commit>]
// --at: another commit instead of the base (to check that a hidden test passes on the real fix).
import { execSync } from 'node:child_process'
import { mkdirSync, readFileSync } from 'node:fs'

const [id, dir] = process.argv.slice(2)
const at = process.argv.includes('--at') ? process.argv[process.argv.indexOf('--at') + 1] : null
const c = JSON.parse(readFileSync(new URL('./cases.json', import.meta.url), 'utf8')).cases.find((x) => x.id === id)
if (!c || !dir) throw new Error('usage: node evals/agent/prepare.mjs <case id> <empty dir> [--at <commit>]')
mkdirSync(dir, { recursive: true })
const sh = (cmd, cwd = dir) => execSync(cmd, { cwd, stdio: ['ignore', 'pipe', 'inherit'], encoding: 'utf8' })
execSync(`git archive ${at ?? c.base} | tar -x -C "${dir}"`, { stdio: 'inherit' })
sh('git init -q -b main && git add -A && git -c user.name=eval -c user.email=eval@localhost commit -qm base')
sh('npm ci --no-audit --no-fund --loglevel=error')
console.log(`${id}: ${dir} at ${at ?? c.base}`)
