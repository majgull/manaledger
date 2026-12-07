-- Limits can differ per person (the owner's account sends more): feedback_limits, read by
-- feedback_slot(), the automatic notes and the screenshot upload rule; empty = the usual limits. A
-- person with their own limits neither counts toward nor waits for the shared 50 a day.
-- (This was first part of 20261102T0500, which a branch applied before it was added; see
-- docs/decisions.md.)

-- Limits for one person, where they differ from the usual ones (empty = the usual limit).
create table if not exists public.feedback_limits (
  user_id          uuid primary key references auth.users on delete cascade,
  reports_per_hour int check (reports_per_hour between 1 and 100),
  reports_per_day  int check (reports_per_day between 1 and 500),
  answers_per_day  int check (answers_per_day between 1 and 500),
  uploads_per_day  int check (uploads_per_day between 1 and 500),
  why              text
);
alter table public.feedback_limits enable row level security;
-- No access rules: only the database's own functions read it.

create or replace function public.feedback_limit(uid uuid, what text) returns int
language sql stable security definer set search_path = public as $$
  select case what
           when 'reports_per_hour' then coalesce(l.reports_per_hour, 5)
           when 'reports_per_day'  then coalesce(l.reports_per_day, 10)
           when 'answers_per_day'  then coalesce(l.answers_per_day, 20)
           when 'uploads_per_day'  then coalesce(l.uploads_per_day, 10)
         end
    from (select 1) one left join feedback_limits l on l.user_id = uid
$$;
revoke all on function public.feedback_limit(uuid, text) from public, anon, authenticated;

-- Screenshot uploads: the person's own daily limit (usually 10).
create or replace function public.feedback_my_upload_limit() returns int
language sql stable security definer set search_path = public as $$
  select public.feedback_limit(auth.uid(), 'uploads_per_day')
$$;
revoke all on function public.feedback_my_upload_limit() from public, anon;
grant execute on function public.feedback_my_upload_limit() to authenticated;
drop policy if exists "signed-in users upload feedback screenshots" on storage.objects;
create policy "signed-in users upload feedback screenshots" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'feedback' and public.feedback_uploads_today() < public.feedback_my_upload_limit());

-- When the next report (what = 'report') or answer ('answer') of a person may go out: after the ones
-- already waiting, within the limits, on the 5-minute grid feedback_retry runs on. now() if at once.
create or replace function public.feedback_slot(uid uuid, what text) returns timestamptz
language plpgsql stable security definer set search_path = public as $$
declare
  t timestamptz := now();
  mine timestamptz[];
  everyone timestamptz[] := '{}';
  n int; earliest timestamptz;
  per_hour int := public.feedback_limit(uid, 'reports_per_hour');
  per_day int := public.feedback_limit(uid, 'reports_per_day');
  answers int := public.feedback_limit(uid, 'answers_per_day');
  own boolean := exists (select 1 from feedback_limits where user_id = uid);
begin
  if what = 'report' then
    select coalesce(array_agg(x order by x), '{}') into mine from (
      select coalesce(release_at, created_at) x from feedback
       where user_id = uid and kind <> 'proposal' and not coalesce(context ? 'channel', false)
         and coalesce(release_at, created_at) > now() - interval '1 day') s;
    select coalesce(array_agg(x order by x), '{}') into everyone from (
      select coalesce(release_at, created_at) x from feedback
       where kind <> 'proposal' and not coalesce(context ? 'channel', false)
         and not exists (select 1 from feedback_limits l where l.user_id = feedback.user_id)
         and coalesce(release_at, created_at) > now() - interval '1 day') s;
  else
    select coalesce(array_agg(x order by x), '{}') into mine from (
      select coalesce(m.release_at, m.created_at) x from feedback_messages m join feedback f on f.id = m.feedback_id
       where f.user_id = uid and m.author = 'user' and coalesce(m.release_at, m.created_at) > now() - interval '1 day') s;
  end if;
  -- First come, first served: not before the last one still waiting.
  if coalesce(array_length(mine, 1), 0) > 0 and mine[array_length(mine, 1)] > t then t := mine[array_length(mine, 1)]; end if;
  loop
    if what = 'report' then
      select count(*), min(x) into n, earliest from unnest(mine) x where x > t - interval '1 hour' and x <= t;
      if n >= per_hour then t := earliest + interval '1 hour'; continue; end if;
      select count(*), min(x) into n, earliest from unnest(mine) x where x > t - interval '1 day' and x <= t;
      if n >= per_day then t := earliest + interval '1 day'; continue; end if;
      select count(*), min(x) into n, earliest from unnest(everyone) x where x > t - interval '1 day' and x <= t;
      if n >= 50 and not own then t := earliest + interval '1 day'; continue; end if;
    else
      select count(*), min(x) into n, earliest from unnest(mine) x where x > t - interval '1 day' and x <= t;
      if n >= answers then t := earliest + interval '1 day'; continue; end if;
    end if;
    exit;
  end loop;
  if t <= now() then return now(); end if;
  return date_bin('5 minutes', t + interval '299 seconds', timestamptz '2000-01-01 00:00+00');
end $$;
revoke all on function public.feedback_slot(uuid, text) from public, anon, authenticated;

create or replace function public.feedback_queue_note() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.release_at is null or new.release_at <= now() then return new; end if;
  insert into feedback_messages (feedback_id, author, body, source, auto) values (new.id, 'dev',
    format('Danke, deine Nachricht ist gespeichert! Weil du gerade viele geschickt hast (sofort gehen höchstens %s pro Stunde und %s am Tag raus), kommt sie %s an die Reihe. Dann schauen wir sie uns an.',
           public.feedback_limit(new.user_id, 'reports_per_hour'), public.feedback_limit(new.user_id, 'reports_per_day'), public.feedback_when(new.release_at)),
    'ai', true);
  return new;
end $$;
revoke all on function public.feedback_queue_note() from public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.feedback_answer_to_github()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare f feedback;
begin
  if new.author <> 'user' then return new; end if;
  -- Waiting for its turn (over 20 a day): feedback_retry sends it and wakes the agent then.
  if new.release_at > now() then
    insert into feedback_messages (feedback_id, author, body, source, auto) values (new.feedback_id, 'dev',
      format('Deine Antwort ist gespeichert. Weil du heute schon viele geschickt hast (sofort gehen höchstens %s am Tag raus), kommt sie %s bei uns an und wir schauen sie uns dann an.',
             public.feedback_limit((select user_id from feedback where id = new.feedback_id), 'answers_per_day'), public.feedback_when(new.release_at)),
      'ai', true);
    return new;
  end if;
  select * into f from feedback where id = new.feedback_id;
  -- A new word from the user opens a finished conversation again (feedback-reply.yml reopens the issue).
  update feedback set needs_agent = f.message !~* '^\s*(live-test|testmeldung)\M[^\n]*[0-9]{6}', seen_at = now(), status = 'new' where id = f.id;
  if f.issue_number is not null then
    perform public.github_dispatch('feedback-reply.yml', jsonb_build_object(
      'issue', f.issue_number::text, 'nickname', public.nickname_of(f.user_id), 'message', new.body, 'message_id', new.id::text));
    if f.urgent then perform public.agent_pump(); end if;
  end if;
  return new;
end $function$;

-- @verify
do $$ begin
  assert public.feedback_limit('00000000-0000-0000-0000-000000000000', 'reports_per_hour') = 5;
  assert public.feedback_limit('00000000-0000-0000-0000-000000000000', 'reports_per_day') = 10;
  assert public.feedback_limit('00000000-0000-0000-0000-000000000000', 'uploads_per_day') = 10;
  assert (select relrowsecurity from pg_class where oid = 'public.feedback_limits'::regclass);
  assert pg_get_functiondef('public.feedback_slot(uuid, text)'::regprocedure) like '%feedback_limit(uid%';
  assert pg_get_functiondef('public.feedback_queue_note()'::regprocedure) like '%reports_per_hour%';
  assert pg_get_functiondef('public.feedback_answer_to_github()'::regprocedure) like '%answers_per_day%';
  assert public.feedback_slot('00000000-0000-0000-0000-000000000000', 'report') <= now() + interval '1 second';
end $$;

-- @down
drop policy if exists "signed-in users upload feedback screenshots" on storage.objects;
create policy "signed-in users upload feedback screenshots" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'feedback' and public.feedback_uploads_today() < 10);
drop function if exists public.feedback_my_upload_limit();

-- When the next report (what = 'report') or answer ('answer') of a person may go out: after the ones
-- already waiting, within the limits, on the 5-minute grid feedback_retry runs on. now() if at once.
create or replace function public.feedback_slot(uid uuid, what text) returns timestamptz
language plpgsql stable security definer set search_path = public as $$
declare
  t timestamptz := now();
  mine timestamptz[];
  everyone timestamptz[] := '{}';
  n int; earliest timestamptz;
begin
  if what = 'report' then
    select coalesce(array_agg(x order by x), '{}') into mine from (
      select coalesce(release_at, created_at) x from feedback
       where user_id = uid and kind <> 'proposal' and not coalesce(context ? 'channel', false)
         and coalesce(release_at, created_at) > now() - interval '1 day') s;
    select coalesce(array_agg(x order by x), '{}') into everyone from (
      select coalesce(release_at, created_at) x from feedback
       where kind <> 'proposal' and not coalesce(context ? 'channel', false)
         and coalesce(release_at, created_at) > now() - interval '1 day') s;
  else
    select coalesce(array_agg(x order by x), '{}') into mine from (
      select coalesce(m.release_at, m.created_at) x from feedback_messages m join feedback f on f.id = m.feedback_id
       where f.user_id = uid and m.author = 'user' and coalesce(m.release_at, m.created_at) > now() - interval '1 day') s;
  end if;
  -- First come, first served: not before the last one still waiting.
  if coalesce(array_length(mine, 1), 0) > 0 and mine[array_length(mine, 1)] > t then t := mine[array_length(mine, 1)]; end if;
  loop
    if what = 'report' then
      select count(*), min(x) into n, earliest from unnest(mine) x where x > t - interval '1 hour' and x <= t;
      if n >= 5 then t := earliest + interval '1 hour'; continue; end if;
      select count(*), min(x) into n, earliest from unnest(mine) x where x > t - interval '1 day' and x <= t;
      if n >= 10 then t := earliest + interval '1 day'; continue; end if;
      select count(*), min(x) into n, earliest from unnest(everyone) x where x > t - interval '1 day' and x <= t;
      if n >= 50 then t := earliest + interval '1 day'; continue; end if;
    else
      select count(*), min(x) into n, earliest from unnest(mine) x where x > t - interval '1 day' and x <= t;
      if n >= 20 then t := earliest + interval '1 day'; continue; end if;
    end if;
    exit;
  end loop;
  if t <= now() then return now(); end if;
  return date_bin('5 minutes', t + interval '299 seconds', timestamptz '2000-01-01 00:00+00');
end $$;
revoke all on function public.feedback_slot(uuid, text) from public, anon, authenticated;

create or replace function public.feedback_queue_note() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.release_at is null or new.release_at <= now() then return new; end if;
  insert into feedback_messages (feedback_id, author, body, source, auto) values (new.id, 'dev',
    format('Danke, deine Nachricht ist gespeichert! Weil du gerade viele geschickt hast (sofort gehen höchstens 5 pro Stunde und 10 am Tag raus), kommt sie %s an die Reihe. Dann schauen wir sie uns an.', public.feedback_when(new.release_at)),
    'ai', true);
  return new;
end $$;
revoke all on function public.feedback_queue_note() from public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.feedback_answer_to_github()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare f feedback;
begin
  if new.author <> 'user' then return new; end if;
  -- Waiting for its turn (over 20 a day): feedback_retry sends it and wakes the agent then.
  if new.release_at > now() then
    insert into feedback_messages (feedback_id, author, body, source, auto) values (new.feedback_id, 'dev',
      format('Deine Antwort ist gespeichert. Weil du heute schon viele geschickt hast (sofort gehen höchstens 20 am Tag raus), kommt sie %s bei uns an und wir schauen sie uns dann an.', public.feedback_when(new.release_at)),
      'ai', true);
    return new;
  end if;
  select * into f from feedback where id = new.feedback_id;
  -- A new word from the user opens a finished conversation again (feedback-reply.yml reopens the issue).
  update feedback set needs_agent = f.message !~* '^\s*(live-test|testmeldung)\M[^\n]*[0-9]{6}', seen_at = now(), status = 'new' where id = f.id;
  if f.issue_number is not null then
    perform public.github_dispatch('feedback-reply.yml', jsonb_build_object(
      'issue', f.issue_number::text, 'nickname', public.nickname_of(f.user_id), 'message', new.body, 'message_id', new.id::text));
    if f.urgent then perform public.agent_pump(); end if;
  end if;
  return new;
end $function$;

drop function if exists public.feedback_limit(uuid, text);
drop table if exists public.feedback_limits;
