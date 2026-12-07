-- Run once in Supabase: Dashboard → SQL Editor → New query → paste → Run.
-- One table holds folders and cards for every user; row-level security
-- makes sure each person only ever sees their own rows.

create table if not exists public.records (
  user_id    uuid    not null default auth.uid() references auth.users on delete cascade,
  id         text    not null,
  kind       text    not null check (kind in ('folder', 'entry')),
  updated_at bigint  not null,
  deleted    boolean not null default false,
  data       jsonb   not null,
  primary key (user_id, id)
);

create index if not exists records_user_updated on public.records (user_id, updated_at);

alter table public.records enable row level security;

create policy "own rows: read"   on public.records for select using (auth.uid() = user_id);
create policy "own rows: insert" on public.records for insert with check (auth.uid() = user_id);
create policy "own rows: update" on public.records for update using (auth.uid() = user_id) with check (auth.uid() = user_id);

-- Last write wins: ignore an upsert that is older than what is stored.
-- (update-2026-10-21.sql extends this with the sync change counter `seq`.)
create or replace function public.records_keep_newest() returns trigger
language plpgsql as $$
begin
  if new.updated_at < old.updated_at then
    return old;
  end if;
  return new;
end $$;

drop trigger if exists records_keep_newest on public.records;
create trigger records_keep_newest before update on public.records
  for each row execute function public.records_keep_newest();

-- Live updates to other devices.
alter publication supabase_realtime add table public.records;

-- Feature requests and bug reports from the app's "Wunsch oder Fehler melden"
-- page. Anyone using the app may send one (signed in or not); nobody can read
-- them through the app. You read them in Dashboard → Table Editor → feedback.
create table if not exists public.feedback (
  id          bigint generated always as identity primary key,
  created_at  timestamptz not null default now(),
  user_id     uuid default auth.uid(),
  kind        text not null check (kind in ('bug', 'wish')),
  message     text not null check (length(message) between 1 and 5000),
  screenshot  text,            -- small JPEG as a data URL, optional
  context     jsonb not null default '{}',
  status      text not null default 'new'   -- your own triage: new / planned / done
);
alter table public.feedback enable row level security;
-- Signed-in users only (hardening.sql adds the rate limit).
drop policy if exists "anyone can send feedback" on public.feedback;
drop policy if exists "signed-in users send feedback" on public.feedback;
create policy "signed-in users send feedback" on public.feedback for insert to authenticated with check (user_id = auth.uid());
