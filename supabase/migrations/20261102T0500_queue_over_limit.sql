-- Nobody is turned away by the limits any more. A report over 5 an hour or 10 a day (50 a day for
-- everyone), or an answer over 20 a day, is saved and waits for its turn: feedback_slot() works out
-- when, first come first served, and the user is told at once in the conversation ("kommt heute um
-- 14:35 Uhr an die Reihe"). feedback_retry() (every 5 minutes) sends it then: the issue, or the
-- comment, and the agent's wake-up. The limits still pace GitHub and the agent; only a runaway device
-- (30 waiting) is refused.

alter table public.feedback add column if not exists release_at timestamptz;
alter table public.feedback_messages add column if not exists release_at timestamptz;
alter table public.feedback_messages add column if not exists auto boolean not null default false;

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

-- "heute um 14:35 Uhr", "morgen um 09:10 Uhr", "am 05.11. um 09:10 Uhr" (Berlin time: the users are in Germany).
create or replace function public.feedback_when(t timestamptz) returns text
language sql stable set search_path = public as $$
  select case (t at time zone 'Europe/Berlin')::date - (now() at time zone 'Europe/Berlin')::date
           when 0 then 'heute um ' when 1 then 'morgen um '
           else 'am ' || to_char(t at time zone 'Europe/Berlin', 'DD.MM.') || ' um ' end
         || to_char(t at time zone 'Europe/Berlin', 'HH24:MI') || ' Uhr'
$$;

-- A report that waits gets an answer right away, saying when its turn comes.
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
drop trigger if exists feedback_queue_note on public.feedback;
create trigger feedback_queue_note after insert on public.feedback for each row execute function public.feedback_queue_note();

CREATE OR REPLACE FUNCTION public.feedback_rate_limit()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare slot timestamptz;
begin
  if new.kind = 'proposal' or new.context ? 'channel' then return new; end if;
  if new.user_id is null then
    raise exception 'FEEDBACK_RATE_LIMIT';
  end if;
  -- Nothing is refused: over the limits a report waits for its turn (feedback_retry sends it then).
  slot := public.feedback_slot(new.user_id, 'report');
  if slot > now() then
    -- Against a runaway device: at most 30 waiting per person.
    if (select count(*) from feedback where user_id = new.user_id and release_at > now()) >= 30 then
      raise exception 'FEEDBACK_RATE_LIMIT';
    end if;
    new.release_at := slot;
  end if;
  return new;
end $function$;

CREATE OR REPLACE FUNCTION public.feedback_answer_limit()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare uid uuid; slot timestamptz;
begin
  if new.author <> 'user' then return new; end if;
  select user_id into uid from feedback where id = new.feedback_id;
  -- Over 20 answers a day an answer waits for its turn instead of being refused.
  slot := public.feedback_slot(uid, 'answer');
  if slot > now() then
    if (select count(*) from feedback_messages m join feedback f on f.id = m.feedback_id
         where f.user_id = uid and m.author = 'user' and m.release_at > now()) >= 30 then
      raise exception 'FEEDBACK_RATE_LIMIT';
    end if;
    new.release_at := slot;
  end if;
  return new;
end $function$;

CREATE OR REPLACE FUNCTION public.feedback_to_github()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare ctx jsonb := coalesce(new.context, '{}'::jsonb) - 'email';
begin
  if new.issue_number is not null then
    new.needs_agent := false;
    return new;
  end if;
  -- Test reports ("… bitte ignorieren") get an issue but don't wake the agent.
  new.needs_agent := new.message !~* '^\s*(live-test|testmeldung)\M[^\n]*[0-9]{6}';
  new.urgent := new.urgent and new.kind = 'bug';
  -- Waiting for its turn (over the limits): feedback_retry sends it when the time comes.
  if new.release_at > now() then return new; end if;
  ctx := ctx || jsonb_build_object('nickname', public.nickname_of(new.user_id), 'urgent', new.urgent,
                                   'screenshot', new.screenshot is not null, 'snapshot', new.snapshot is not null);
  new.github_request_id := public.github_dispatch('feedback-issue.yml', jsonb_build_object(
    'feedback_id', new.id::text, 'kind', new.kind, 'message', left(new.message, 5000), 'context', left(ctx::text, 20000)));
  return new;
end $function$;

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

CREATE OR REPLACE FUNCTION public.feedback_retry()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare f record; m record; a record; ctx jsonb;
begin
  -- Reports and answers whose turn has come (they waited because of the limits): send them now.
  for f in select * from feedback
            where release_at <= now() and issue_number is null and dispatched_at is null and dispatch_tries = 0
              and release_at > now() - interval '2 days'
            order by release_at, id limit 20 loop
    ctx := (coalesce(f.context, '{}'::jsonb) - 'email') || jsonb_build_object('nickname', public.nickname_of(f.user_id),
             'urgent', f.urgent, 'screenshot', f.screenshot is not null, 'snapshot', f.snapshot is not null);
    update feedback set github_request_id = public.github_dispatch('feedback-issue.yml', jsonb_build_object(
             'feedback_id', f.id::text, 'kind', f.kind, 'message', left(f.message, 5000), 'context', left(ctx::text, 20000))),
           dispatched_at = now()
     where id = f.id;
  end loop;
  for m in select fm.id, fm.body, fm.feedback_id, fb.issue_number, fb.user_id, fb.message from feedback_messages fm join feedback fb on fb.id = fm.feedback_id
            where fm.author = 'user' and fm.release_at <= now() and fm.dispatched_at is null and fm.delivered_at is null
              and fm.dispatch_tries = 0 and fb.issue_number is not null and fm.release_at > now() - interval '2 days'
            order by fm.release_at, fm.id limit 20 loop
    update feedback set needs_agent = m.message !~* '^\s*(live-test|testmeldung)\M[^\n]*[0-9]{6}', status = 'new' where id = m.feedback_id;
    perform public.github_dispatch('feedback-reply.yml', jsonb_build_object(
      'issue', m.issue_number::text, 'nickname', public.nickname_of(m.user_id), 'message', m.body, 'message_id', m.id::text));
    update feedback_messages set dispatched_at = now() where id = m.id;
  end loop;
  -- Reports that didn't become an issue: send again, waiting 15 min × 2^tries since the last send.
  for f in select * from feedback
            where issue_number is null and coalesce(release_at, created_at) between now() - interval '2 days' and now() and dispatch_tries < 6
              and coalesce(dispatched_at, created_at) < now() - interval '15 minutes' * power(2, dispatch_tries)
            order by id limit 20 loop
    ctx := (coalesce(f.context, '{}'::jsonb) - 'email') || jsonb_build_object('nickname', public.nickname_of(f.user_id),
             'urgent', f.urgent, 'screenshot', f.screenshot is not null, 'snapshot', f.snapshot is not null);
    update feedback set github_request_id = public.github_dispatch('feedback-issue.yml', jsonb_build_object(
             'feedback_id', f.id::text, 'kind', f.kind, 'message', left(f.message, 5000), 'context', left(ctx::text, 20000))),
           dispatch_tries = dispatch_tries + 1, dispatched_at = now()
     where id = f.id;
  end loop;
  -- The user's replies the issue didn't get (once their report has one).
  for m in select fm.id, fm.body, fb.issue_number, fb.user_id from feedback_messages fm join feedback fb on fb.id = fm.feedback_id
            where fm.author = 'user' and fm.delivered_at is null and fb.issue_number is not null
              and coalesce(fm.release_at, fm.created_at) between now() - interval '2 days' and now() and fm.dispatch_tries < 6
              and coalesce(fm.dispatched_at, fm.created_at) < now() - interval '15 minutes' * power(2, fm.dispatch_tries)
            order by fm.id limit 20 loop
    perform public.github_dispatch('feedback-reply.yml', jsonb_build_object(
      'issue', m.issue_number::text, 'nickname', public.nickname_of(m.user_id), 'message', m.body, 'message_id', m.id::text));
    update feedback_messages set dispatch_tries = dispatch_tries + 1, dispatched_at = now() where id = m.id;
  end loop;
  -- Wake-ups the routine refused (not 2xx) or didn't answer within 10 minutes: their issues wait again.
  for a in select af.request, af.issues from agent_fires af left join net._http_response r on r.id = af.request
            where af.failed is false and af.at between now() - interval '6 hours' and now() - interval '2 minutes'
              and ((r.id is null and af.at < now() - interval '10 minutes')
                   or r.timed_out or r.error_msg is not null or r.status_code not between 200 and 299) loop
    update agent_fires set failed = true where request = a.request;
    update feedback set needs_agent = true where issue_number = any (a.issues);
  end loop;
end $function$;

CREATE OR REPLACE FUNCTION public.feedback_stuck()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select jsonb_build_object(
    'reports_without_issue', (select count(*) from feedback where issue_number is null
                                and coalesce(release_at, created_at) between now() - interval '7 days' and now() - interval '1 hour'),
    'waiting_for_their_turn', (select count(*) from feedback where release_at > now())
                              + (select count(*) from feedback_messages where release_at > now()),
    'replies_not_delivered', (select count(*) from feedback_messages fm join feedback f on f.id = fm.feedback_id
                                where fm.author = 'user' and fm.delivered_at is null and f.issue_number is not null
                                  and coalesce(fm.release_at, fm.created_at) between now() - interval '7 days' and now() - interval '1 hour'),
    'failed_wakes_24h', (select count(*) from agent_fires where failed and at > now() - interval '1 day'),
    -- Open conversations where the last word is the user's and nobody answered for 36 hours: the agent
    -- isn't answering (Claude's limit, the scheduled task, its token), whatever the reason.
    'users_waiting_36h', (select count(*) from feedback f
       where f.issue_number is not null and f.status <> 'done'
         and f.message !~* '^\s*(live-test|testmeldung)\M[^\n]*[0-9]{6}'
         and coalesce((select m.author from feedback_messages m where m.feedback_id = f.id and not m.auto order by m.created_at desc, m.id desc limit 1),
                      case when f.kind = 'proposal' then 'dev' else 'user' end) = 'user'
         and coalesce((select max(m.created_at) from feedback_messages m where m.feedback_id = f.id and not m.auto), f.created_at) < now() - interval '36 hours'))
$function$;

-- @verify
do $$ begin
  assert public.feedback_slot('00000000-0000-0000-0000-000000000000', 'report') <= now() + interval '1 second';
  assert public.feedback_when(now()) like 'heute um %';
  assert pg_get_functiondef('public.feedback_rate_limit()'::regprocedure) like '%feedback_slot%';
  assert pg_get_functiondef('public.feedback_retry()'::regprocedure) like '%whose turn has come%';
  assert (public.feedback_stuck() ? 'waiting_for_their_turn');
end $$;

-- @down
drop trigger if exists feedback_queue_note on public.feedback;
drop function if exists public.feedback_queue_note();
CREATE OR REPLACE FUNCTION public.feedback_rate_limit()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if new.kind = 'proposal' or new.context ? 'channel' then return new; end if;
  if new.user_id is null then
    raise exception 'FEEDBACK_RATE_LIMIT';
  end if;
  if (select count(*) from feedback where user_id = new.user_id and kind <> 'proposal' and not coalesce(context ? 'channel', false) and created_at > now() - interval '1 hour') >= 5
     or (select count(*) from feedback where user_id = new.user_id and kind <> 'proposal' and not coalesce(context ? 'channel', false) and created_at > now() - interval '1 day') >= 10
     or (select count(*) from feedback where kind <> 'proposal' and not coalesce(context ? 'channel', false) and created_at > now() - interval '1 day') >= 50 then
    raise exception 'FEEDBACK_RATE_LIMIT';
  end if;
  return new;
end $function$;

CREATE OR REPLACE FUNCTION public.feedback_answer_limit()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if new.author = 'user' and (select count(*) from feedback_messages m join feedback f on f.id = m.feedback_id
       where f.user_id = auth.uid() and m.author = 'user' and m.created_at > now() - interval '1 day') >= 20 then
    raise exception 'FEEDBACK_RATE_LIMIT';
  end if;
  return new;
end $function$;

CREATE OR REPLACE FUNCTION public.feedback_to_github()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare ctx jsonb := coalesce(new.context, '{}'::jsonb) - 'email';
begin
  if new.issue_number is not null then
    new.needs_agent := false;
    return new;
  end if;
  -- Test reports ("… bitte ignorieren") get an issue but don't wake the agent.
  new.needs_agent := new.message !~* '^\s*(live-test|testmeldung)\M[^\n]*[0-9]{6}';
  new.urgent := new.urgent and new.kind = 'bug';
  ctx := ctx || jsonb_build_object('nickname', public.nickname_of(new.user_id), 'urgent', new.urgent,
                                   'screenshot', new.screenshot is not null, 'snapshot', new.snapshot is not null);
  new.github_request_id := public.github_dispatch('feedback-issue.yml', jsonb_build_object(
    'feedback_id', new.id::text, 'kind', new.kind, 'message', left(new.message, 5000), 'context', left(ctx::text, 20000)));
  return new;
end $function$;

CREATE OR REPLACE FUNCTION public.feedback_answer_to_github()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare f feedback;
begin
  if new.author <> 'user' then return new; end if;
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

CREATE OR REPLACE FUNCTION public.feedback_retry()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare f record; m record; a record; ctx jsonb;
begin
  -- Reports that didn't become an issue: send again, waiting 15 min × 2^tries since the last send.
  for f in select * from feedback
            where issue_number is null and created_at > now() - interval '2 days' and dispatch_tries < 6
              and coalesce(dispatched_at, created_at) < now() - interval '15 minutes' * power(2, dispatch_tries)
            order by id limit 20 loop
    ctx := (coalesce(f.context, '{}'::jsonb) - 'email') || jsonb_build_object('nickname', public.nickname_of(f.user_id),
             'urgent', f.urgent, 'screenshot', f.screenshot is not null, 'snapshot', f.snapshot is not null);
    update feedback set github_request_id = public.github_dispatch('feedback-issue.yml', jsonb_build_object(
             'feedback_id', f.id::text, 'kind', f.kind, 'message', left(f.message, 5000), 'context', left(ctx::text, 20000))),
           dispatch_tries = dispatch_tries + 1, dispatched_at = now()
     where id = f.id;
  end loop;
  -- The user's replies the issue didn't get (once their report has one).
  for m in select fm.id, fm.body, fb.issue_number, fb.user_id from feedback_messages fm join feedback fb on fb.id = fm.feedback_id
            where fm.author = 'user' and fm.delivered_at is null and fb.issue_number is not null
              and fm.created_at > now() - interval '2 days' and fm.dispatch_tries < 6
              and coalesce(fm.dispatched_at, fm.created_at) < now() - interval '15 minutes' * power(2, fm.dispatch_tries)
            order by fm.id limit 20 loop
    perform public.github_dispatch('feedback-reply.yml', jsonb_build_object(
      'issue', m.issue_number::text, 'nickname', public.nickname_of(m.user_id), 'message', m.body, 'message_id', m.id::text));
    update feedback_messages set dispatch_tries = dispatch_tries + 1, dispatched_at = now() where id = m.id;
  end loop;
  -- Wake-ups the routine refused (not 2xx) or didn't answer within 10 minutes: their issues wait again.
  for a in select af.request, af.issues from agent_fires af left join net._http_response r on r.id = af.request
            where af.failed is false and af.at between now() - interval '6 hours' and now() - interval '2 minutes'
              and ((r.id is null and af.at < now() - interval '10 minutes')
                   or r.timed_out or r.error_msg is not null or r.status_code not between 200 and 299) loop
    update agent_fires set failed = true where request = a.request;
    update feedback set needs_agent = true where issue_number = any (a.issues);
  end loop;
end $function$;

CREATE OR REPLACE FUNCTION public.feedback_stuck()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select jsonb_build_object(
    'reports_without_issue', (select count(*) from feedback where issue_number is null
                                and created_at between now() - interval '7 days' and now() - interval '1 hour'),
    'replies_not_delivered', (select count(*) from feedback_messages fm join feedback f on f.id = fm.feedback_id
                                where fm.author = 'user' and fm.delivered_at is null and f.issue_number is not null
                                  and fm.created_at between now() - interval '7 days' and now() - interval '1 hour'),
    'failed_wakes_24h', (select count(*) from agent_fires where failed and at > now() - interval '1 day'),
    -- Open conversations where the last word is the user's and nobody answered for 36 hours: the agent
    -- isn't answering (Claude's limit, the scheduled task, its token), whatever the reason.
    'users_waiting_36h', (select count(*) from feedback f
       where f.issue_number is not null and f.status <> 'done'
         and f.message !~* '^\s*(live-test|testmeldung)\M[^\n]*[0-9]{6}'
         and coalesce((select m.author from feedback_messages m where m.feedback_id = f.id order by m.created_at desc, m.id desc limit 1),
                      case when f.kind = 'proposal' then 'dev' else 'user' end) = 'user'
         and coalesce((select max(m.created_at) from feedback_messages m where m.feedback_id = f.id), f.created_at) < now() - interval '36 hours'))
$function$;
drop function if exists public.feedback_when(timestamptz);
drop function if exists public.feedback_slot(uuid, text);
alter table public.feedback_messages drop column if exists auto;
alter table public.feedback_messages drop column if exists release_at;
alter table public.feedback drop column if exists release_at;
