-- Update of 21 October 2026 (after the full code review). Safe to run more than once.
-- Supabase → SQL Editor → New query → paste this whole file → Run.
-- The app works before and after; after it, devices sync by a server-side change
-- counter instead of their own clocks.

-- ---------------------------------------------------------------------------
-- 1. Sync by a server change counter (not the devices' clocks)
--    Cards scanned offline, or on a phone whose clock is wrong, were sometimes
--    never seen by the other devices. Every insert/update now gets the next
--    number; devices ask for "everything after number N".

create sequence if not exists public.records_seq;
alter table public.records add column if not exists seq bigint;

create or replace function public.records_stamp_seq() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  new.seq := nextval('public.records_seq');
  return new;
end $$;

create or replace function public.records_keep_newest() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.updated_at < old.updated_at then
    return old; -- older than what's stored: ignored (and no new number)
  end if;
  new.seq := nextval('public.records_seq');
  return new;
end $$;

drop trigger if exists records_stamp_seq on public.records;
create trigger records_stamp_seq before insert on public.records
  for each row execute function public.records_stamp_seq();

-- Number the rows that are already there (oldest first).
update public.records r set seq = n.s
  from (select user_id, id, nextval('public.records_seq') as s
          from (select user_id, id from public.records where seq is null order by updated_at) o) n
 where r.user_id = n.user_id and r.id = n.id and r.seq is null;

create index if not exists records_user_seq on public.records (user_id, seq);

-- Deleted rows are removed after 90 days. A device that hasn't synced since
-- then downloads everything once, so it learns about those deletions.
create table if not exists public.sync_info (
  id         int primary key default 1 check (id = 1),
  purged_seq bigint not null default 0
);
insert into public.sync_info (id) values (1) on conflict (id) do nothing;
alter table public.sync_info enable row level security; -- read only through sync_horizon()

create or replace function public.sync_horizon() returns bigint
language sql stable security definer set search_path = public as $$
  select purged_seq from sync_info where id = 1
$$;
revoke all on function public.sync_horizon() from public, anon;
grant execute on function public.sync_horizon() to authenticated;

create or replace function backup.purge_deleted() returns integer
language plpgsql security definer set search_path = public as $$
declare
  n integer;
  top bigint;
begin
  with gone as (
    delete from public.records
     where deleted and updated_at < (extract(epoch from now() - interval '90 days') * 1000)::bigint
    returning seq
  )
  select count(*)::integer, max(seq) into n, top from gone;
  if top is not null then
    update public.sync_info set purged_seq = greatest(purged_seq, top) where id = 1;
  end if;
  return n;
end $$;

-- ---------------------------------------------------------------------------
-- 2. Limits per account, so one account can't fill the free 500 MB for everyone

-- One card or folder is 1-3 KB; 32 KB leaves lots of room.
alter table public.records drop constraint if exists records_data_size;
alter table public.records add constraint records_data_size check (pg_column_size(data) < 32768) not valid;

-- At most 50,000 rows (cards and folders, including the trash) per account.
create or replace function public.records_cap() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  u uuid;
begin
  for u in select distinct user_id from added loop
    if (select count(*) from public.records where user_id = u) > 50000 then
      raise exception 'RECORDS_LIMIT: this account has reached 50,000 cards and folders';
    end if;
  end loop;
  return null;
end $$;
drop trigger if exists records_cap on public.records;
create trigger records_cap after insert on public.records
  referencing new table as added for each statement execute function public.records_cap();

-- ---------------------------------------------------------------------------
-- 3. Nightly price job: one odd record no longer stops it for everyone

create or replace function prices.finish_day(today date default current_date) returns text
language plpgsql security definer set search_path = prices, public as $$
declare
  st settings;
  -- pg_net keeps HTTP answers for a few hours; they'd make the database look fuller than it is.
  mb int := ((pg_database_size(current_database()) - coalesce(pg_total_relation_size(to_regclass('net._http_response')), 0)) / 1048576)::int;
  cut date; s series; k int; w int; i int; wk date; v int;
  nweur int[]; nweurf int[]; nwusd int[]; nwusdf int[];
  dropped int;
begin
  if exists (select 1 from runs where day = today and finished is not null) then return 'already done'; end if;
  insert into runs (day) values (today) on conflict (day) do nothing;

  -- a) Stay inside the free database: shrink the windows when it gets full.
  select * into st from settings;
  if mb > st.shrink_hard_mb then update settings set daily_days = least(daily_days, 30), weekly_years = least(weekly_years, 1);
  elsif mb > st.shrink_mb then update settings set daily_days = least(daily_days, 60), weekly_years = least(weekly_years, 2);
  end if;
  select * into st from settings;

  -- b) Everyone's collection value today (binders only, foil-aware).
  -- In its own block: one odd record must never stop compaction and the size guard below.
  begin
  insert into portfolio (user_id, day, eur, usd, cards)
  select e.user_id, today,
         coalesce(sum(e.qty * coalesce(prices.at(sr, case when e.foil then 'eurf' else 'eur' end, today),
                                       prices.at(sr, 'eur', today), e.eur_now)), 0),
         coalesce(sum(e.qty * coalesce(prices.at(sr, case when e.foil then 'usdf' else 'usd' end, today),
                                       prices.at(sr, 'usd', today), e.usd_now)), 0),
         least(coalesce(sum(e.qty), 0), 2147483647)::int
    from (
      select r.user_id, prices.key_of(r.data->'card') as key, -- quantities and foil come from the app: read them defensively
             case when r.data->>'qty' ~ '^[0-9]{1,6}$' then (r.data->>'qty')::bigint else 0 end as qty,
             coalesce(r.data->>'foil' = 'true', false) as foil,
             prices.cents(r.data->'card'->'prices'->>'eur') as eur_now,
             prices.cents(r.data->'card'->'prices'->>'usd') as usd_now
        from public.records r
        join public.records f on f.user_id = r.user_id and f.id = r.data->>'folderId'
                             and f.kind = 'folder' and not f.deleted and f.data->>'kind' = 'binder'
       where r.kind = 'entry' and not r.deleted
    ) e
    left join series sr on sr.key = e.key
   group by e.user_id
  on conflict (user_id, day) do update set eur = excluded.eur, usd = excluded.usd, cards = excluded.cards;
  exception when others then
    raise warning 'collection values skipped: %', sqlerrm;
  end;

  -- c) Older collection values: keep the last day of each week.
  delete from portfolio p
   where p.day < today - st.daily_days
     and exists (select 1 from portfolio q where q.user_id = p.user_id and q.day > p.day
                   and date_trunc('week', q.day) = date_trunc('week', p.day));
  delete from portfolio where day < today - make_interval(years => st.weekly_years);

  -- d) Daily prices older than the window become one value per week.
  cut := date_trunc('week', today - st.daily_days)::date; -- only whole weeks move
  for s in select * from series where d0 < cut loop
    k := cut - s.d0; -- number of daily values to move out
    nweur := s.weur; nweurf := s.weurf; nwusd := s.wusd; nwusdf := s.wusdf;
    if s.w0 is null then s.w0 := date_trunc('week', s.d0)::date; end if;
    for i in 1 .. least(k, coalesce(array_length(s.eur, 1), 0)) loop
      wk := date_trunc('week', s.d0 + i - 1)::date;
      w := (wk - s.w0) / 7 + 1;
      -- later days of the week overwrite earlier ones: the week's last price
      if s.eur[i]  is not null then nweur  := prices.put(nweur,  w, s.eur[i]);  end if;
      if s.eurf[i] is not null then nweurf := prices.put(nweurf, w, s.eurf[i]); end if;
      if s.usd[i]  is not null then nwusd  := prices.put(nwusd,  w, s.usd[i]);  end if;
      if s.usdf[i] is not null then nwusdf := prices.put(nwusdf, w, s.usdf[i]); end if;
    end loop;
    -- a week with no price at all still needs its slot
    w := (cut - s.w0) / 7;
    if coalesce(array_length(nweur, 1), 0) < w then nweur := prices.put(nweur, w, null); end if;
    if coalesce(array_length(nweurf, 1), 0) < w then nweurf := prices.put(nweurf, w, null); end if;
    if coalesce(array_length(nwusd, 1), 0) < w then nwusd := prices.put(nwusd, w, null); end if;
    if coalesce(array_length(nwusdf, 1), 0) < w then nwusdf := prices.put(nwusdf, w, null); end if;
    update series set
      w0 = s.w0, weur = nweur, weurf = nweurf, wusd = nwusd, wusdf = nwusdf,
      eur = coalesce(eur[k + 1:], '{}'), eurf = coalesce(eurf[k + 1:], '{}'),
      usd = coalesce(usd[k + 1:], '{}'), usdf = coalesce(usdf[k + 1:], '{}'),
      d0 = cut
     where key = s.key;
  end loop;

  -- e) Weekly values older than the limit are dropped.
  cut := date_trunc('week', today - make_interval(years => st.weekly_years))::date;
  update series set
    weur = coalesce(weur[((cut - w0) / 7) + 1:], '{}'), weurf = coalesce(weurf[((cut - w0) / 7) + 1:], '{}'),
    wusd = coalesce(wusd[((cut - w0) / 7) + 1:], '{}'), wusdf = coalesce(wusdf[((cut - w0) / 7) + 1:], '{}'),
    w0 = cut
   where w0 < cut;

  -- f) Printings nobody has had for a year.
  delete from series where last_wanted < today - 365;
  get diagnostics dropped = row_count;

  update runs set finished = now(),
         note = format('db %s MB, daily %s d, weekly %s y, %s printings, %s dropped, %s/%s batches failed',
                       mb, st.daily_days, st.weekly_years, (select count(*) from series), dropped,
                       (select count(*) from queue where day = today and status = 'failed'),
                       (select batches from runs where day = today))
   where day = today;
  delete from runs where day < today - 60;
  return (select note from runs where day = today);
end $$;

-- The internal price functions are only for the jobs above, not for the API.
revoke all on all functions in schema prices from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 4. Feedback: no anonymous writes, daily limits (each report starts a GitHub run)

drop policy if exists "anyone can send feedback" on public.feedback;
drop policy if exists "anyone can upload feedback screenshots" on storage.objects;

create or replace function public.feedback_rate_limit() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.user_id is null then
    raise exception 'FEEDBACK_RATE_LIMIT';
  end if;
  if (select count(*) from feedback where user_id = new.user_id and created_at > now() - interval '1 hour') >= 5
     or (select count(*) from feedback where user_id = new.user_id and created_at > now() - interval '1 day') >= 10
     or (select count(*) from feedback where created_at > now() - interval '1 day') >= 50 then
    raise exception 'FEEDBACK_RATE_LIMIT';
  end if;
  return new;
end $$;

alter table public.feedback drop constraint if exists feedback_sizes;
alter table public.feedback add constraint feedback_sizes
  check (coalesce(length(screenshot), 0) <= 300000 and pg_column_size(context) <= 20000) not valid;

-- Screenshot uploads: at most 10 a day per person.
create or replace function public.feedback_uploads_today() returns bigint
language sql stable security definer set search_path = storage as $$
  select count(*) from storage.objects
   where bucket_id = 'feedback' and owner = auth.uid() and created_at > now() - interval '1 day'
$$;
revoke all on function public.feedback_uploads_today() from public, anon;
grant execute on function public.feedback_uploads_today() to authenticated;

drop policy if exists "signed-in users upload feedback screenshots" on storage.objects;
create policy "signed-in users upload feedback screenshots" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'feedback' and public.feedback_uploads_today() < 10);

-- ---------------------------------------------------------------------------
-- 5. The scheduler's own log grows by ~45,000 rows a year: keep two weeks.

select cron.unschedule('manaledger-cron-log') where exists (select 1 from cron.job where jobname = 'manaledger-cron-log');
select cron.schedule('manaledger-cron-log', '47 3 * * *', $$delete from cron.job_run_details where end_time < now() - interval '14 days'$$);

-- ---------------------------------------------------------------------------
-- 6. Internal functions are not for the API. (Trigger functions keep working:
--    triggers don't need this permission.)

revoke all on all functions in schema backup from public, anon, authenticated;
revoke all on function public.records_keep_newest() from public, anon, authenticated;
revoke all on function public.records_stamp_seq() from public, anon, authenticated;
revoke all on function public.records_cap() from public, anon, authenticated;
revoke all on function public.feedback_rate_limit() from public, anon, authenticated;
do $$ begin
  if to_regprocedure('public.feedback_to_github()') is not null then
    revoke all on function public.feedback_to_github() from public, anon, authenticated;
  end if;
  if to_regprocedure('public.check_invite()') is not null then
    revoke all on function public.check_invite() from public, anon, authenticated;
  end if;
end $$;

select 'ManaLedger update 2026-10-21 installed' as result;
