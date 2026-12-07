#!/usr/bin/env node
// Turns a backup file into SQL that puts the cards and folders back.
//
//   node scripts/restore-backup.mjs backups/2026-10-21.json.gz            > restore.sql
//   node scripts/restore-backup.mjs backup.json.gz --user anna@example.org > restore.sql
//
// Then paste restore.sql into Supabase → SQL Editor and run it.
//
// - Accounts are matched by e-mail, so it also works after the database was
//   rebuilt and people signed up again (new account ids).
// - Restored rows get a fresh timestamp, so every phone and computer takes
//   the restored version on its next sync (last write wins).
// - Rows that exist now but not in the backup are left alone.
// - --prices also restores the price history and collection values
//   (only where they are missing; nothing current is overwritten).
import { readFileSync } from 'node:fs'
import { gunzipSync } from 'node:zlib'

const args = process.argv.slice(2)
const file = args.find((a) => !a.startsWith('--') && args[args.indexOf(a) - 1] !== '--user')
const onlyUser = args.includes('--user') ? args[args.indexOf('--user') + 1]?.toLowerCase() : null
const withPrices = args.includes('--prices')
if (!file) {
  console.error('Usage: node scripts/restore-backup.mjs <backup.json[.gz]> [--user e-mail] [--prices]')
  process.exit(1)
}

const raw = readFileSync(file)
const backup = JSON.parse((file.endsWith('.gz') ? gunzipSync(raw) : raw).toString('utf8'))
if (!Array.isArray(backup.records) || !Array.isArray(backup.users)) {
  console.error('This does not look like a ManaLedger backup (records/users missing).')
  process.exit(1)
}

const emailOf = new Map(backup.users.map((u) => [u.id, String(u.email ?? '').toLowerCase()]))
const rows = backup.records
  .map((r) => ({ email: emailOf.get(r.user_id), id: r.id, kind: r.kind, deleted: r.deleted, data: r.data }))
  .filter((r) => r.email && (!onlyUser || r.email === onlyUser))

const perUser = new Map()
for (const r of rows) perUser.set(r.email, (perUser.get(r.email) ?? 0) + 1)
console.error(`Backup from ${backup.taken_at}: ${rows.length} rows for ${perUser.size} account(s).`)
for (const [email, n] of perUser) console.error(`  ${email}: ${n}`)
if (!rows.length) process.exit(1)

// Dollar-quoting with a tag that cannot appear in the data.
let tag = 'manaledger'
const json = JSON.stringify(rows)
while (json.includes(`$${tag}$`)) tag += 'x'

process.stdout.write(`-- ManaLedger restore from ${backup.taken_at}${onlyUser ? ` for ${onlyUser}` : ''}
begin;
with backup as (
  select * from jsonb_to_recordset($${tag}$${json}$${tag}$::jsonb)
    as b(email text, id text, kind text, deleted boolean, data jsonb)
), stamp as (select (extract(epoch from now()) * 1000)::bigint as now)
insert into public.records (user_id, id, kind, updated_at, deleted, data)
select u.id, b.id, b.kind, stamp.now, b.deleted, b.data || jsonb_build_object('updatedAt', stamp.now)
  from backup b
  join auth.users u on lower(u.email) = b.email
  cross join stamp
on conflict (user_id, id) do update
  set kind = excluded.kind, updated_at = excluded.updated_at, deleted = excluded.deleted, data = excluded.data;

-- Accounts in the backup that don't exist (yet): sign up again, then rerun.
select distinct b.email as "missing account"
  from jsonb_to_recordset($${tag}$${JSON.stringify([...perUser.keys()].map((email) => ({ email })))}$${tag}$::jsonb) as b(email text)
 where not exists (select 1 from auth.users u where lower(u.email) = b.email);
${withPrices ? pricesSql() : ''}commit;
`)

function pricesSql() {
  const series = backup.price_series ?? []
  const portfolio = (backup.portfolio ?? [])
    .map((p) => ({ ...p, email: emailOf.get(p.user_id) }))
    .filter((p) => p.email && (!onlyUser || p.email === onlyUser))
  console.error(`Price history: ${series.length} printings, ${portfolio.length} collection-value days.`)
  const q = (v) => `$${tag}$${JSON.stringify(v)}$${tag}$::jsonb`
  return `
-- Price history (shared) and collection values (matched by e-mail).
insert into prices.series select * from jsonb_populate_recordset(null::prices.series, ${q(series)}) on conflict (key) do nothing;
insert into prices.portfolio (user_id, day, eur, usd, cards)
select u.id, p.day, p.eur, p.usd, p.cards
  from jsonb_to_recordset(${q(portfolio)}) as p(email text, day date, eur bigint, usd bigint, cards int)
  join auth.users u on lower(u.email) = p.email
on conflict (user_id, day) do nothing;
`
}
