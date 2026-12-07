// Offline test of what a branch may apply to the production database: node scripts/migrate-parse.test.mjs
import assert from 'node:assert'
import { readdirSync, readFileSync } from 'node:fs'
import { parse, branchHold } from './migrate-parse.mjs'

const file = (up) => `${up}\n-- @verify\nselect 1;\n-- @down\nselect 1;\n`
const existing = new Set(['public.agent_wake', 'agent_wake'])
const exists = async (_kind, name) => existing.has(name)
const hold = (up) => branchHold(parse('20990101T0000_x.sql', file(up)), exists)

// Only new things: applied on the branch.
assert.strictEqual(
  await hold(`
    create table public.wishlist (id uuid primary key, user_id uuid not null, name text);
    alter table public.wishlist enable row level security;
    create policy "own rows" on public.wishlist for all using (user_id = auth.uid());
    alter table public.records add column if not exists note text;
    create index wishlist_user on public.wishlist (user_id);
    create or replace function public.wishlist_count() returns int language sql security definer as $$ select count(*)::int from public.wishlist; $$;
    revoke all on function public.wishlist_count() from public;
    grant execute on function public.wishlist_count() to authenticated;
    insert into public.wishlist (id, user_id, name) values (gen_random_uuid(), gen_random_uuid(), 'x');
    create trigger wishlist_touch before update on public.wishlist for each row execute function public.wishlist_count();`),
  '',
)
// What a function body says doesn't count (it isn't run by the migration).
assert.strictEqual(await hold(`create function public.cleanup() returns void language plpgsql as $$ begin drop table if exists x; delete from y; end $$;`), '')

// Anything that changes what exists waits for main.
const held = async (up, why) => {
  const r = await hold(up)
  assert.ok(r.includes(why), `expected "${why}", got "${r}" for: ${up}`)
}
await held(`create or replace function public.agent_wake(secret text, issue int) returns void language sql as $$ select 1 $$;`, 'replaces the existing function agent_wake')
await held(`create policy "everyone" on public.feedback for select using (true);`, 'adds an access rule to feedback')
await held(`grant select on public.feedback to anon;`, 'changes access to feedback')
await held(`grant select on all tables in schema public to anon;`, 'changes access to a whole schema')
await held(`revoke execute on function public.agent_ok(text) from service_role;`, 'changes access to agent_ok')
await held(`drop policy if exists "own" on public.records;`, 'drops something')
await held(`drop function if exists public.old_thing(int);`, 'drops something')
await held(`alter policy "own" on public.records using (true);`, 'changes something that exists')
await held(`alter table public.records disable row level security;`, 'switches off row level security')
await held(`do $$ begin perform 1; end $$;`, 'runs a do-block')
await held(`select cron.schedule('tidy', '0 3 * * *', $$select 1$$);`, 'changes a scheduled job')
await held(`select public.agent_pump();`, 'calls a function')
await held(`insert into public.feedback (body) values ('x');`, 'adds rows to feedback')
await held(`create trigger spy after insert on public.records for each row execute function public.f();`, 'adds a trigger to records')
await held(`create extension if not exists http;`, 'installs an extension')
await held(`delete from public.records where false;`, 'changes or removes existing data')
// An apostrophe in a comment is not a string: what comes after it is still read (0500 slipped through
// on a branch this way: "the agent's wake-up" hid the trigger and function changes after it).
await held(`-- Sends it then (the issue, and the agent's wake-up).
alter table public.feedback add column if not exists release_at timestamptz;
drop trigger if exists feedback_note on public.feedback;
create or replace function public.agent_wake(secret text, issue int) returns void language sql set search_path to 'public' as $$ select 1 $$;`, 'drops something')
await held(`-- the user's note
create or replace function public.agent_wake(secret text, issue int) returns void language sql as $$ select 1 $$;
comment on function public.agent_wake(text, int) is 'wakes the agent';`, 'replaces the existing function agent_wake')
// …and a quote or comment marker inside a string or a body doesn't hide anything either.
await held(`create or replace function public.helper() returns text language sql as $f$ select 'it''s -- not a comment' || $$x$$ $f$;
comment on column public.feedback.release_at is 'when it''s sent -- then';
drop policy if exists "own" on public.records;`, 'drops something')

// The migration that slipped through: held back now.
const q = new URL('../supabase/migrations/20261102T0500_queue_over_limit.sql', import.meta.url)
assert.ok((await branchHold(parse('20261102T0500_queue_over_limit.sql', readFileSync(q, 'utf8')), async () => true)).includes('drops something'))

// Every migration in the repository still parses.
const dir = new URL('../supabase/migrations/', import.meta.url)
for (const f of readdirSync(dir).filter((f) => f.endsWith('.sql'))) {
  const m = parse(f, readFileSync(new URL(f, dir), 'utf8'))
  assert.ok(m.up && Array.isArray(m.holds) && Array.isArray(m.replaces), f)
}
console.log('migrations: branch rules as expected')
