-- Price history, collected by the database itself every night.
--
--  03:05 UTC  prices.start_day()  lists every printing anyone has (binders,
--             decks, wishlists) and queues Scryfall lookups, 75 per request.
--  03:05–04:59 prices.pump()      every minute: sends a few queued requests
--             through pg_net (gentle on Scryfall), stores the answers.
--  05:00      prices.finish_day() records each person's collection value,
--             compacts old history and keeps the database inside its limits.
--
-- Storage, compact and self-limiting:
--  - one row per printing (key 'set/number', e.g. 'm11/149'), shared by
--    everyone; prices in cents as integer arrays: daily for the last
--    `daily_days` (120), then one value per week (the week's last price)
--    for `weekly_years` (5) years, then dropped;
--  - printings nobody has had for a year are removed;
--  - if the database grows past 350 / 420 MB the windows shrink by
--    themselves (60 days / 2 years, then 30 days / 1 year).
-- About 3 KB per printing per year: 10,000 printings ≈ 30 MB a year.

create schema if not exists prices;

create table if not exists prices.series (
  key         text primary key,           -- lower(set) || '/' || collector_number
  d0          date not null,              -- day of daily[1]
  eur         int[] not null default '{}', -- cents, null = no price that day
  eurf        int[] not null default '{}',
  usd         int[] not null default '{}',
  usdf        int[] not null default '{}',
  w0          date,                       -- Monday of weekly[1]
  weur        int[] not null default '{}',
  weurf       int[] not null default '{}',
  wusd        int[] not null default '{}',
  wusdf       int[] not null default '{}',
  last_wanted date not null default current_date
);

-- Each person's collection value per day (binders only), compacted to
-- one row per week after `daily_days`.
create table if not exists prices.portfolio (
  user_id uuid not null references auth.users on delete cascade,
  day     date not null,
  eur     bigint not null, -- cents
  usd     bigint not null,
  cards   int not null,
  primary key (user_id, day)
);

create table if not exists prices.settings (
  id           int primary key default 1 check (id = 1),
  daily_days   int not null default 120,
  weekly_years int not null default 5,
  per_minute   int not null default 8, -- Scryfall requests sent per minute
  shrink_mb    int not null default 350, -- above this: 60 days daily, 2 years weekly
  shrink_hard_mb int not null default 420 -- above this: 30 days daily, 1 year weekly
);
alter table prices.settings add column if not exists shrink_mb int not null default 350;
alter table prices.settings add column if not exists shrink_hard_mb int not null default 420;
insert into prices.settings default values on conflict do nothing;

create table if not exists prices.runs (
  day       date primary key,
  started   timestamptz not null default now(),
  batches   int not null default 0,
  finished  timestamptz,
  note      text
);

create table if not exists prices.queue (
  day     date not null,
  batch   int not null,
  ids     jsonb not null,
  status  text not null default 'pending', -- pending, sent, done, failed
  tries   int not null default 0,
  req_id  bigint,
  sent_at timestamptz,
  primary key (day, batch)
);

-- ---------------------------------------------------------------------------
-- Helpers

create or replace function prices.cents(v text) returns int
language sql immutable as $$ select case when v is null or v = '' then null else round(v::numeric * 100)::int end $$;

create or replace function prices.key_of(card jsonb) returns text
language sql immutable as $$ select lower(card->>'set') || '/' || (card->>'collector_number') $$;

-- Sets arr[i] := v, padding with nulls; arrays always start at index 1
-- (plain assignment into an empty array would start it at i instead).
create or replace function prices.put(arr int[], i int, v int) returns int[]
language plpgsql immutable as $$
declare n int := coalesce(array_length(arr, 1), 0);
begin
  if i < 1 then return arr; end if;
  if i <= n then arr[i] := v; return arr; end if;
  return arr || array_fill(null::int, array[i - n - 1]) || v;
end $$;

-- Value of a series on a day (daily if available, else that week's value).
create or replace function prices.at(s prices.series, which text, d date) returns int
language plpgsql stable as $$
declare
  daily int[]; weekly int[]; i int;
begin
  daily  := case which when 'eur' then s.eur when 'eurf' then s.eurf when 'usd' then s.usd else s.usdf end;
  weekly := case which when 'eur' then s.weur when 'eurf' then s.weurf when 'usd' then s.wusd else s.wusdf end;
  if d >= s.d0 then
    -- the latest known value on or before d (prices can be missing for a day)
    for i in reverse least(d - s.d0 + 1, coalesce(array_length(daily, 1), 0)) .. 1 loop
      if daily[i] is not null then return daily[i]; end if;
    end loop;
  end if;
  if s.w0 is not null then
    for i in reverse least((date_trunc('week', d)::date - s.w0) / 7 + 1, coalesce(array_length(weekly, 1), 0)) .. 1 loop
      if weekly[i] is not null then return weekly[i]; end if;
    end loop;
  end if;
  return null;
end $$;

-- ---------------------------------------------------------------------------
-- 1. Queue today's lookups

create or replace function prices.start_day(today date default current_date) returns int
language plpgsql security definer set search_path = prices, public as $$
declare
  n int;
begin
  if exists (select 1 from runs where day = today) then return 0; end if;
  insert into runs (day) values (today);

  drop table if exists wanted;
  create temp table wanted on commit drop as
    select distinct prices.key_of(r.data->'card') as key,
           lower(r.data->'card'->>'set') as set,
           r.data->'card'->>'collector_number' as num
      from public.records r
     where r.kind = 'entry' and not r.deleted
       and r.data->'card'->>'set' is not null and r.data->'card'->>'collector_number' is not null;

  update series s set last_wanted = today from wanted w where s.key = w.key;

  insert into queue (day, batch, ids)
  select today, b, jsonb_agg(jsonb_build_object('set', set, 'collector_number', num))
    from (select set, num, (row_number() over (order by key) - 1) / 75 as b from wanted) x
   group by b;
  get diagnostics n = row_count;
  update runs set batches = n where day = today;
  delete from queue where day < today - 7;
  return n;
end $$;

-- ---------------------------------------------------------------------------
-- 2. Send requests, store answers (every minute while there is work)

create or replace function prices.store(today date, cards jsonb) returns int
language plpgsql security definer set search_path = prices, public as $$
declare
  c jsonb; k text; i int; n int := 0;
begin
  for c in select * from jsonb_array_elements(coalesce(cards, '[]'::jsonb)) loop
    k := prices.key_of(c);
    insert into series (key, d0) values (k, today) on conflict (key) do nothing;
    select today - d0 + 1 into i from series where key = k;
    update series set
      eur  = prices.put(eur,  i, prices.cents(c->'prices'->>'eur')),
      eurf = prices.put(eurf, i, prices.cents(c->'prices'->>'eur_foil')),
      usd  = prices.put(usd,  i, prices.cents(c->'prices'->>'usd')),
      usdf = prices.put(usdf, i, prices.cents(c->'prices'->>'usd_foil')),
      last_wanted = greatest(last_wanted, today)
    where key = k;
    n := n + 1;
  end loop;
  return n;
end $$;

create or replace function prices.pump(today date default current_date) returns text
language plpgsql security definer set search_path = prices, public, extensions as $$
declare
  q record;
  per int := (select per_minute from settings);
  sent int := 0; stored int := 0;
begin
  -- Collect answers.
  for q in
    select qu.batch, qu.tries, r.status_code, r.content, r.timed_out, r.error_msg
      from queue qu join net._http_response r on r.id = qu.req_id
     where qu.day = today and qu.status = 'sent'
  loop
    if q.status_code = 200 then
      stored := stored + prices.store(today, (q.content::jsonb)->'data');
      update queue set status = 'done' where day = today and batch = q.batch;
    else
      update queue set status = case when q.tries >= 3 then 'failed' else 'pending' end
       where day = today and batch = q.batch;
    end if;
  end loop;
  -- Requests that never got an answer go back in line.
  update queue set status = case when tries >= 3 then 'failed' else 'pending' end
   where day = today and status = 'sent' and sent_at < now() - interval '10 minutes';

  -- Send the next few.
  for q in select batch, ids from queue where day = today and status = 'pending' order by batch limit per loop
    update queue set
      status = 'sent', tries = tries + 1, sent_at = now(),
      req_id = net.http_post(
        url := 'https://api.scryfall.com/cards/collection',
        body := jsonb_build_object('identifiers', q.ids),
        headers := jsonb_build_object('Content-Type', 'application/json', 'Accept', 'application/json', 'User-Agent', 'Manaledger/1.0 (price history; github.com/majgull/manaledger)'),
        timeout_milliseconds := 30000)
     where day = today and batch = q.batch;
    sent := sent + 1;
  end loop;

  if exists (select 1 from runs where day = today and finished is null)
     and not exists (select 1 from queue where day = today and status in ('pending', 'sent')) then
    perform prices.finish_day(today);
  end if;
  return format('stored %s, sent %s', stored, sent);
end $$;

-- ---------------------------------------------------------------------------
-- 3. Collection values, compaction, limits (idempotent; also runs at 05:00)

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
                           and coalesce(f.data->>'demo', 'false') <> 'true' -- the example collection isn't yours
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

-- ---------------------------------------------------------------------------
-- 4. For the app (signed-in users)

-- History of a few printings, for the price chart on a card.
create or replace function public.price_history(keys text[]) returns table (
  key text, d0 date, eur int[], eurf int[], usd int[], usdf int[], w0 date, weur int[], weurf int[], wusd int[], wusdf int[]
) language sql stable security definer set search_path = prices as $$
  select key, d0, eur, eurf, usd, usdf, w0, weur, weurf, wusd, wusdf
    from series where key = any(keys[1:50])
$$;

-- My collection value over time.
create or replace function public.my_value_history() returns table (day date, eur bigint, usd bigint, cards int)
language sql stable security definer set search_path = prices as $$
  select day, eur, usd, cards from portfolio where user_id = auth.uid() order by day
$$;

-- My biggest price movers over the last `days` days: the 10 biggest rises
-- and 10 biggest drops in value of my copies (decks and wishlists excluded).
create or replace function public.my_movers(days int, cur text default 'eur') returns table (
  entry_id text, qty int, now_cents int, then_cents int
) language sql stable security definer set search_path = prices, public as $$
  with mine as (
    select r.id, (r.data->>'qty')::int as qty, s,
           (case when cur = 'usd' then 'usd' else 'eur' end) || (case when coalesce((r.data->>'foil')::boolean, false) then 'f' else '' end) as which
      from public.records r
      join public.records f on f.user_id = r.user_id and f.id = r.data->>'folderId'
                           and f.kind = 'folder' and not f.deleted and f.data->>'kind' = 'binder'
                           and coalesce(f.data->>'demo', 'false') <> 'true' -- the example collection isn't yours
      join series s on s.key = prices.key_of(r.data->'card')
     where r.user_id = auth.uid() and r.kind = 'entry' and not r.deleted
  ), ch as (
    select id, qty, prices.at(s, which, current_date) as n, prices.at(s, which, current_date - greatest(1, least(days, 3650))) as t from mine
  ), moved as (
    select * from ch where n is not null and t is not null and n <> t
  )
  (select id, qty, n, t from moved where n > t order by (n - t) * qty desc limit 10)
  union all
  (select id, qty, n, t from moved where n < t order by (n - t) * qty asc limit 10)
$$;

-- The earliest price known for a printing (weekly history first, then daily).
create or replace function prices.earliest(s prices.series, which text) returns int
language plpgsql stable as $$
declare
  daily int[]; weekly int[]; v int;
begin
  daily  := case which when 'eur' then s.eur when 'eurf' then s.eurf when 'usd' then s.usd else s.usdf end;
  weekly := case which when 'eur' then s.weur when 'eurf' then s.weurf when 'usd' then s.wusd else s.wusdf end;
  foreach v in array weekly loop if v is not null then return v; end if; end loop;
  foreach v in array daily loop if v is not null then return v; end if; end loop;
  return null;
end $$;

-- The change in my collection's value over `days` days, split in two (binders only):
--  - price change of my cards: each card's price today vs. its price when the period began,
--    or when I added it, or when tracking began, whichever is latest. No purchase prices needed.
--  - added: the cards added during the period, at their price when added.
-- days = 0: since the beginning.
create or replace function public.my_value_split(days int, cur text default 'eur') returns table (
  then_cents bigint, now_cents bigint, cards int, added_cents bigint, added_cards int
) language sql stable security definer set search_path = prices, public as $$
  with mine as (
    select (r.data->>'qty')::int as qty, s,
           coalesce(to_timestamp((r.data->>'addedAt')::bigint / 1000.0)::date, current_date) as added,
           (case when cur = 'usd' then 'usd' else 'eur' end) || (case when coalesce((r.data->>'foil')::boolean, false) then 'f' else '' end) as which
      from public.records r
      join public.records f on f.user_id = r.user_id and f.id = r.data->>'folderId'
                           and f.kind = 'folder' and not f.deleted and f.data->>'kind' = 'binder'
                           and coalesce(f.data->>'demo', 'false') <> 'true' -- the example collection isn't yours
      join series s on s.key = prices.key_of(r.data->'card')
     where r.user_id = auth.uid() and r.kind = 'entry' and not r.deleted
  ), p as (
    select qty, added,
           case when days > 0 then current_date - least(days, 3650) else date '1990-01-01' end as start,
           prices.at(s, which, current_date) as n, s, which
      from mine
  ), q as (
    select qty, added >= start and days > 0 as is_new, n,
           coalesce(prices.at(s, which, greatest(start, added)), prices.earliest(s, which)) as t
      from p
  )
  select coalesce(sum(t::bigint * qty), 0) as then_cents, coalesce(sum(n::bigint * qty), 0) as now_cents, coalesce(sum(qty), 0)::int as cards,
         coalesce(sum(t::bigint * qty) filter (where is_new), 0) as added_cents, coalesce(sum(qty) filter (where is_new), 0)::int as added_cards
    from q where n is not null and t is not null
$$;

revoke all on function public.price_history(text[]) from public, anon;
revoke all on function public.my_value_history() from public, anon;
revoke all on function public.my_movers(int, text) from public, anon;
revoke all on function public.my_value_split(int, text) from public, anon;
grant execute on function public.price_history(text[]) to authenticated;
grant execute on function public.my_value_history() to authenticated;
grant execute on function public.my_movers(int, text) to authenticated;
grant execute on function public.my_value_split(int, text) to authenticated;

-- Status for the daily health check (numbers only).
create or replace function public.price_status() returns jsonb
language sql stable security definer set search_path = prices as $$
  select jsonb_build_object(
    'last_finished', (select max(day) from runs where finished is not null),
    'printings', (select count(*) from series),
    'note', (select note from runs where finished is not null order by day desc limit 1))
$$;
revoke all on function public.price_status() from public;
grant execute on function public.price_status() to anon, authenticated;

-- ---------------------------------------------------------------------------
-- Schedule

select cron.unschedule(jobname) from cron.job where jobname in ('manaledger-prices-start', 'manaledger-prices-pump', 'manaledger-prices-finish');
select cron.schedule('manaledger-prices-start', '5 3 * * *', 'select prices.start_day()');
select cron.schedule('manaledger-prices-pump', '* 3,4 * * *', 'select prices.pump()');
select cron.schedule('manaledger-prices-finish', '0 5 * * *', 'select prices.finish_day()');
