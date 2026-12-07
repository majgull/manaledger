// Reading a migration file: its sections, what kind of change it is, and what a branch may apply.
// Used by scripts/migrate.mjs; tested offline by scripts/migrate-parse.test.mjs.
import { createHash } from 'node:crypto'

/**
 * Text without comments, quoted strings and $$-bodies: what the statements themselves do. One pass,
 * left to right, whichever starts first wins: an apostrophe in a comment ("the agent's turn") is not
 * the start of a string. (Stripping strings before comments once hid every statement after such a
 * comment, so a branch applied a change to existing functions on the production database.)
 */
const bare = (sql) =>
  sql.replace(/\$((?:[A-Za-z_]\w*)?)\$[\s\S]*?\$\1\$|'(?:[^']|'')*'|--[^\n]*|\/\*[\s\S]*?\*\//g, (m) => (m.startsWith("'") ? "''" : ' '))

const NAME = String.raw`((?:"[^"]+"|\w+)(?:\.(?:"[^"]+"|\w+))?)`
const TOUCH = [
  new RegExp(String.raw`\bdrop\s+table\s+(?:if\s+exists\s+)?${NAME}`, 'gi'),
  new RegExp(String.raw`\balter\s+table\s+(?:if\s+exists\s+)?(?:only\s+)?${NAME}\s+(?:drop\s+column|alter\s+column\s+\S+\s+(?:set\s+data\s+)?type|rename)`, 'gi'),
  new RegExp(String.raw`\bdelete\s+from\s+(?:only\s+)?${NAME}`, 'gi'),
  new RegExp(String.raw`\bupdate\s+(?:only\s+)?${NAME}\s+(?:as\s+\w+\s+)?set\b`, 'gi'),
  new RegExp(String.raw`\btruncate\s+(?:table\s+)?(?:only\s+)?${NAME}`, 'gi'),
]
const DESTRUCTIVE = /\b(drop\s+(table|schema|view|materialized\s+view|type|extension)|drop\s+column|truncate|delete\s+from|update\s+\S+\s+(as\s+\w+\s+)?set|alter\s+column\s+\S+\s+(set\s+data\s+)?type|rename\s+(to|column))\b/i

export function parse(name, text) {
  const v = /^\s*--\s*@verify\s*$/im.exec(text)
  const d = /^\s*--\s*@down\s*$/im.exec(text)
  const cut = (a, b) => text.slice(a, b ?? text.length).trim()
  const upEnd = Math.min(v?.index ?? Infinity, d?.index ?? Infinity)
  const up = cut(0, upEnd === Infinity ? undefined : upEnd)
  const verify = v ? cut(v.index + v[0].length, d && d.index > v.index ? d.index : undefined) : ''
  const down = d ? cut(d.index + d[0].length, v && v.index > d.index ? v.index : undefined) : ''
  const list = (key) =>
    (new RegExp(String.raw`^\s*--\s*@${key}:\s*(.+)$`, 'im').exec(up)?.[1] ?? '')
      .split(',')
      .map((s) => s.trim().replace(/^public\./, ''))
      .filter(Boolean)
  const body = bare(up)
  const touched = new Set()
  for (const re of TOUCH) for (const m of body.matchAll(re)) touched.add(m[1].replace(/"/g, ''))
  return {
    version: name.replace(/\.sql$/, ''),
    up,
    verify,
    down: /^\s*(--[^\n]*\s*)*$/.test(down) ? '' : down,
    kind: DESTRUCTIVE.test(body) ? 'contract' : 'expand',
    ...branchRules(body),
    touched: [...touched],
    expectRowLoss: list('expect-row-loss'),
    drops: list('drops'),
    checksum: createHash('sha256').update(text).digest('hex').slice(0, 16),
  }
}

const norm = (n) => n.replace(/"/g, '').replace(/^public\./, '').toLowerCase()

/**
 * What a branch may not apply before review, even when nothing is deleted: a branch (a wish's preview,
 * a fix in progress) runs against the production database, so only new things may appear there. A
 * change to something that exists (a function's new body, an access rule, a trigger on an existing
 * table, a scheduled job, an opaque do-block) waits until the branch is merged and its tests are green.
 *   holds:    reasons found in the file itself
 *   replaces: functions and views created with "or replace", held back if they exist already
 */
function branchRules(body) {
  const created = new Set(
    [...body.matchAll(new RegExp(String.raw`\bcreate\s+(?:or\s+replace\s+)?(?:unlogged\s+)?(?:table|function|view|materialized\s+view|sequence|type)\s+(?:if\s+not\s+exists\s+)?${NAME}`, 'gi'))].map((m) => norm(m[1])),
  )
  const holds = []
  const hold = (re, why) => re.test(body) && holds.push(why)
  hold(/\bdrop\s+(?!table\b|schema\b|view\b|materialized\s+view\b|type\b|extension\b)(function|policy|trigger|index|sequence|constraint|default|not\s+null|role|publication)\b/i, 'drops something')
  hold(/\balter\s+(policy|function|view|trigger|role|default\s+privileges)\b/i, 'changes something that exists')
  hold(/\bdisable\s+row\s+level\s+security\b|\bno\s+force\s+row\s+level\s+security\b/i, 'switches off row level security')
  hold(/\bdo\s*(?:language\s+\w+\s*)?;/i, 'runs a do-block')
  hold(/\bcron\s*\.\s*(schedule|unschedule|alter_job)\b/i, 'changes a scheduled job')
  hold(/\bvault\s*\.\s*(create|update)_secret\b/i, 'changes a secret')
  hold(/(?:^|;)\s*(?:select|call|perform)\b/i, 'calls a function')
  hold(/\bcreate\s+extension\b/i, 'installs an extension')
  hold(/\balter\s+(?:database|system|schema|extension)\b/i, 'changes database settings')

  // Access and behaviour added to things that exist already.
  for (const m of body.matchAll(new RegExp(String.raw`\bcreate\s+policy\s+(?:"[^"]+"|\w+)\s+on\s+${NAME}`, 'gi')))
    if (!created.has(norm(m[1]))) holds.push(`adds an access rule to ${norm(m[1])}`)
  for (const m of body.matchAll(new RegExp(String.raw`\bcreate\s+(?:or\s+replace\s+)?(?:constraint\s+)?trigger\s+\w+\s+[\s\S]*?\bon\s+${NAME}`, 'gi')))
    if (!created.has(norm(m[1]))) holds.push(`adds a trigger to ${norm(m[1])}`)
  for (const m of body.matchAll(new RegExp(String.raw`\b(grant|revoke)\s+[\w\s,]+?\s+(?:on|from)\s+(?:table\s+|function\s+|sequence\s+|all\s+\w+\s+in\s+schema\s+)?${NAME}`, 'gi'))) {
    const all = /\ball\s+\w+\s+in\s+schema/i.test(m[0])
    if (all || !created.has(norm(m[2]))) holds.push(`changes access to ${all ? 'a whole schema' : norm(m[2])}`)
  }
  for (const m of body.matchAll(new RegExp(String.raw`\binsert\s+into\s+${NAME}`, 'gi')))
    if (!created.has(norm(m[1]))) holds.push(`adds rows to ${norm(m[1])}`)
  const replaces = [...body.matchAll(new RegExp(String.raw`\bcreate\s+or\s+replace\s+(function|view)\s+${NAME}`, 'gi'))].map((m) => ({ kind: m[1].toLowerCase(), name: m[2].replace(/"/g, '') }))
  return { holds: [...new Set(holds)], replaces }
}

/** Why a branch must leave this change for main, or '' if it may apply it now. `exists(kind, name)` asks the database. */
export async function branchHold(m, exists) {
  if (m.kind === 'contract') return 'changes or removes existing data'
  if (m.holds.length) return m.holds.join(', ')
  for (const r of m.replaces) if (await exists(r.kind, r.name)) return `replaces the existing ${r.kind} ${norm(r.name)}`
  return ''
}
