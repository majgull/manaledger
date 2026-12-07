// Database changes, applied automatically and checked (see supabase/migrations/README.md).
//
//   SUPABASE_DB_URL=… node scripts/migrate.mjs status
//   SUPABASE_DB_URL=… node scripts/migrate.mjs apply [--branch]   (--branch: only new things, scripts/migrate-parse.mjs)
//   SUPABASE_DB_URL=… node scripts/migrate.mjs down <version>      (undo one applied change)
//
// Safety, in order:
//   1. Each change runs in one transaction with its own @verify checks: any error → nothing changed.
//   2. Destructive changes ("contract": drop, delete, update, truncate, type changes) first copy the
//      tables they touch into the ops schema (kept 14 days), inside the same transaction.
//   3. After commit, a health check compares the database with before: tables, row counts, row level
//      security, policies, functions, and the live app and API answering. Anything off → the change's
//      @down section runs at once and the check repeats.
//   4. The workflow keeps a full pg_dump from right before (30 days) for anything worse.
// Writes a report (Markdown) to $MIGRATE_REPORT if set. Exit code 1 = something needs a look.
import pg from 'pg'
import { appendFileSync, readdirSync, readFileSync } from 'node:fs'
import { parse, branchHold } from './migrate-parse.mjs'

import { pathToFileURL } from 'node:url'
const DIR = process.env.MIGRATIONS_DIR ? pathToFileURL(process.env.MIGRATIONS_DIR.replace(/\/?$/, '/')) : new URL('../supabase/migrations/', import.meta.url)
const URL_ = process.env.SUPABASE_DB_URL
if (!URL_) throw new Error('SUPABASE_DB_URL is not set')
const local = /localhost|127\.0\.0\.1|host=\/|@\/|%2F/.test(URL_)
const db = new pg.Client({ connectionString: URL_, ssl: local ? false : { rejectUnauthorized: false }, application_name: 'manaledger-migrate' })

const lines = []
const say = (s = '') => {
  console.log(s)
  lines.push(s)
}
const report = () => process.env.MIGRATE_REPORT && appendFileSync(process.env.MIGRATE_REPORT, lines.join('\n') + '\n')

// ---------------------------------------------------------------------------
// Reading migration files

/** Whether a function or view exists already (a branch may only add new ones). */
async function exists(kind, name) {
  const [schema, fn] = name.includes('.') ? name.split('.') : ['public', name]
  if (kind === 'view') return !!(await db.query('select to_regclass($1) as r', [`${schema}.${fn}`])).rows[0].r
  const q = 'select exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = $1 and p.proname = $2) as e'
  return (await db.query(q, [schema, fn])).rows[0].e
}

function files() {
  return readdirSync(DIR)
    .filter((f) => /^\d{8}T?\d{0,6}[_-].+\.sql$/.test(f))
    .sort()
    .map((f) => parse(f, readFileSync(new URL(f, DIR), 'utf8')))
}

// ---------------------------------------------------------------------------
// Health: what the database looks like, and whether the app can still use it

async function health() {
  const tables = (
    await db.query(`
      select c.relname as name, c.relrowsecurity as rls,
             (select count(*)::int from pg_policies p where p.schemaname = 'public' and p.tablename = c.relname) as policies
        from pg_class c join pg_namespace n on n.oid = c.relnamespace
       where n.nspname = 'public' and c.relkind in ('r', 'p') order by 1`)
  ).rows
  for (const t of tables) t.rows = Number((await db.query(`select count(*) from public."${t.name}"`)).rows[0].count)
  const functions = (await db.query(`select distinct p.proname as name from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public'`)).rows.map((r) => r.name)
  const live = []
  if (process.env.APP_URL) {
    const r = await fetch(process.env.APP_URL).catch((e) => ({ ok: false, status: e.message }))
    live.push({ what: 'app', ok: r.ok, status: r.status })
  }
  if (process.env.SUPABASE_URL && process.env.SUPABASE_ANON_KEY) {
    // The API reads the schema anew; then a plain read as a stranger must work (and see nothing private).
    await db.query(`notify pgrst, 'reload schema'`).catch(() => {})
    await new Promise((r) => setTimeout(r, 3000))
    const r = await fetch(`${process.env.SUPABASE_URL}/rest/v1/feedback?select=id&limit=1`, {
      headers: { apikey: process.env.SUPABASE_ANON_KEY, Authorization: `Bearer ${process.env.SUPABASE_ANON_KEY}` },
    }).catch((e) => ({ ok: false, status: e.message, json: async () => null }))
    // 200 with nothing visible, or a plain refusal: the API is up. 5xx (e.g. schema cache broken) or private rows: not.
    const body = r.ok ? await r.json() : null
    live.push({ what: 'api', ok: r.ok ? Array.isArray(body) && body.length === 0 : Number(r.status) < 500, status: r.status })
  }
  return { tables, functions, live }
}

function problems(before, after, m) {
  const out = []
  const was = new Map(before.tables.map((t) => [t.name, t]))
  for (const t of after.tables) {
    const b = was.get(t.name)
    if (!t.rls && (!b || b.rls)) out.push(`table ${t.name} has no row level security (anyone with the app's key could read it)`)
    if (!b) continue
    was.delete(t.name)
    if (t.policies < b.policies && !m.drops.includes(t.name)) out.push(`table ${t.name}: ${b.policies - t.policies} access rule(s) fewer`)
    const lost = b.rows - t.rows
    if (lost > Math.max(5, b.rows * 0.01) && !m.expectRowLoss.includes(t.name)) out.push(`table ${t.name}: ${lost} of ${b.rows} rows gone`)
  }
  for (const name of was.keys()) if (!m.drops.includes(name)) out.push(`table ${name} is gone`)
  for (const f of before.functions) if (!after.functions.includes(f) && !m.drops.includes(f)) out.push(`function ${f} is gone`)
  for (const l of after.live) if (!l.ok) out.push(`${l.what === 'app' ? 'the app' : 'the API'} does not answer properly (${l.status})`)
  return out
}

// ---------------------------------------------------------------------------

async function setup() {
  await db.query(`
    create schema if not exists ops;
    revoke all on schema ops from public;
    create table if not exists ops.migrations (
      version    text primary key,
      applied_at timestamptz not null default now(),
      checksum   text not null,
      kind       text not null,
      down       text not null default ''
    );`)
}

async function applyOne(m) {
  await db.query('begin')
  try {
    await db.query(`set local lock_timeout = '10s'; set local statement_timeout = '120s'`)
    const copies = []
    if (m.kind === 'contract')
      for (const t of m.touched) {
        const q = t.includes('.') ? t : `public.${t}`
        if (!(await db.query('select to_regclass($1) as r', [q])).rows[0].r) continue
        const copy = `${q.replace('.', '__')}__${m.version}`.slice(0, 63)
        await db.query(`drop table if exists ops."${copy}"`) // left from an earlier, undone run
        await db.query(`create table ops."${copy}" as table ${q.split('.').map((x) => `"${x}"`).join('.')}`)
        copies.push(`ops."${copy}"`)
      }
    await db.query(m.up)
    if (m.verify) await db.query(m.verify)
    await db.query('insert into ops.migrations (version, checksum, kind, down) values ($1, $2, $3, $4)', [m.version, m.checksum, m.kind, m.down])
    await db.query('commit')
    return { ok: true, copies }
  } catch (e) {
    await db.query('rollback').catch(() => {})
    return { ok: false, error: e.message }
  }
}

async function downOne(version, down) {
  await db.query('begin')
  try {
    await db.query(`set local lock_timeout = '10s'; set local statement_timeout = '120s'`)
    if (down) await db.query(down)
    await db.query('delete from ops.migrations where version = $1', [version])
    await db.query('commit')
    await db.query(`notify pgrst, 'reload schema'`).catch(() => {})
    return { ok: true }
  } catch (e) {
    await db.query('rollback').catch(() => {})
    return { ok: false, error: e.message }
  }
}

async function main() {
  const [cmd = 'status', arg] = process.argv.slice(2)
  await db.connect()
  await setup()
  const applied = new Map((await db.query('select version, checksum from ops.migrations')).rows.map((r) => [r.version, r.checksum]))
  const all = files()
  const pending = all.filter((m) => !applied.has(m.version))
  for (const m of all) if (applied.has(m.version) && applied.get(m.version) !== m.checksum) say(`⚠️ ${m.version} was changed after it was applied; changes to applied files are not re-run. Add a new migration instead.`)

  if (cmd === 'status') {
    for (const m of all) say(`${applied.has(m.version) ? '✓' : '·'} ${m.version} (${m.kind}${m.down ? '' : ', no @down'})`)
    let due = pending.length
    if (process.argv.includes('--branch')) for (const m of pending) if (await branchHold(m, exists)) due--
    if (process.env.GITHUB_OUTPUT) appendFileSync(process.env.GITHUB_OUTPUT, `pending=${due}\n`)
    return 0
  }

  if (cmd === 'down') {
    const row = (await db.query('select down from ops.migrations where version = $1', [arg])).rows[0]
    if (!row) return say(`${arg} is not applied.`), 1
    const r = await downOne(arg, row.down)
    say(r.ok ? `↩️ ${arg} undone.` : `❌ Undoing ${arg} failed: ${r.error}`)
    return r.ok ? 0 : 1
  }

  if (cmd !== 'apply') throw new Error(`unknown command ${cmd}`)
  const branch = process.argv.includes('--branch')
  let todo = pending
  if (branch) {
    // A branch runs against the production database before review: only new things (scripts/migrate-parse.mjs).
    todo = []
    for (const m of pending) {
      const why = await branchHold(m, exists)
      if (why) say(`⏸ ${m.version} ${why}: it runs only after merging into main.`)
      else todo.push(m)
    }
  }
  if (!todo.length) {
    say('Nothing to apply.')
    return 0
  }
  for (const m of todo) {
    if (m.kind === 'contract' && !m.down) {
      say(`❌ ${m.version} changes existing data but has no @down section. Not applied.`)
      return 1
    }
    const before = await health()
    const r = await applyOne(m)
    if (!r.ok) {
      say(`❌ ${m.version} failed and was rolled back completely (nothing changed): ${r.error}`)
      return 1
    }
    const after = await health()
    const issues = problems(before, after, m)
    if (!issues.length) {
      say(`✅ ${m.version} applied (${m.kind}) and checked.${r.copies.length ? ` Copies of the old data: ${r.copies.join(', ')} (kept 14 days).` : ''}`)
      continue
    }
    say(`⚠️ ${m.version} was applied, but the check found:`)
    for (const i of issues) say(`   - ${i}`)
    if (!m.down) {
      say(`❌ It has no @down section, so it could not be undone automatically. The pre-change dump is attached to this run.`)
      return 1
    }
    const d = await downOne(m.version, m.down)
    if (!d.ok) {
      say(`❌ Undoing it failed: ${d.error}. The pre-change dump is attached to this run${r.copies.length ? `; old data also in ${r.copies.join(', ')}` : ''}.`)
      return 1
    }
    const again = problems(before, await health(), m)
    say(again.length ? `❌ Undone, but still not healthy: ${again.join('; ')}` : `↩️ Undone automatically; the database is as before.`)
    return 1
  }
  // Old copies of changed data go after 14 days.
  const old = (await db.query(`select table_name from information_schema.tables where table_schema = 'ops' and table_name <> 'migrations'`)).rows
  for (const { table_name } of old) {
    const v = /__(\d{8})T?\d*[_-]/.exec(table_name)?.[1]
    if (v && Date.now() - Date.parse(`${v.slice(0, 4)}-${v.slice(4, 6)}-${v.slice(6, 8)}`) > 14 * 86_400_000) await db.query(`drop table ops."${table_name}"`)
  }
  return 0
}

main()
  .then((code) => {
    report()
    return db.end().then(() => process.exit(code))
  })
  .catch((e) => {
    say(`❌ ${e.message}`)
    report()
    process.exit(1)
  })
