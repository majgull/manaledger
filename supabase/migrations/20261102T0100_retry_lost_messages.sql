-- Nothing a user sends gets lost when a request fails once (#130). The database starts GitHub workflows
-- and wakes the agent with one HTTP request each (pg_net); if GitHub refused it, or Actions couldn't
-- run it (out of minutes: GitHub still answers 204), the report never became an issue, a reply never
-- reached it, a wake-up was lost and still counted toward the caps. Now:
--   * feedback_retry(), every 5 minutes: a report without an issue is sent again after 15 min, 30 min,
--     1 h, … (6 tries, about 16 hours); a reply the issue never got (feedback-reply.yml marks each
--     one delivered) likewise; a wake-up the routine refused or didn't answer puts its issues back in
--     the queue and doesn't count toward the daily caps. The workflows don't create a second issue
--     or comment (they look for the first, and run one at a time per report and per reply).
--   * feedback_stuck(): counts for the daily health check (maintenance.yml), which fails on them.

alter table public.feedback add column if not exists dispatch_tries int not null default 0;
alter table public.feedback add column if not exists dispatched_at timestamptz;
alter table public.feedback_messages add column if not exists dispatch_tries int not null default 0;
alter table public.feedback_messages add column if not exists dispatched_at timestamptz;
alter table public.feedback_messages add column if not exists delivered_at timestamptz;
alter table public.agent_fires add column if not exists failed boolean;
-- Replies sent before this change count as delivered (there was no record); only new ones are retried.
update public.feedback_messages set delivered_at = created_at where author = 'user' and delivered_at is null;
-- Wake-ups before this change aren't judged afterwards.
update public.agent_fires set failed = false where failed is null;
alter table public.agent_fires alter column failed set default false;

-- The user's replies carry their id, so feedback-reply.yml can mark them delivered.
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
  update feedback set needs_agent = f.message !~* '(bitte ignorieren|live-test|testmeldung)', seen_at = now(), status = 'new' where id = f.id;
  if f.issue_number is not null then
    perform public.github_dispatch('feedback-reply.yml', jsonb_build_object(
      'issue', f.issue_number::text, 'nickname', public.nickname_of(f.user_id), 'message', new.body, 'message_id', new.id::text));
    if f.urgent then perform public.agent_pump(); end if;
  end if;
  return new;
end $function$;

-- feedback-reply.yml, after posting: this reply has reached the issue.
create or replace function public.agent_reply_delivered(secret text, message_id bigint)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.agent_ok(secret) then raise exception 'forbidden'; end if;
  update feedback_messages set delivered_at = coalesce(delivered_at, now()) where id = message_id and author = 'user';
end $$;
revoke all on function public.agent_reply_delivered(text, bigint) from public, authenticated;
grant execute on function public.agent_reply_delivered(text, bigint) to anon;

CREATE OR REPLACE FUNCTION public.agent_pump()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare
  url text; token text; waiting int[]; hurry boolean := false; fix boolean := false;
begin
  select decrypted_secret into url from vault.decrypted_secrets where name = 'routine_fire_url';
  select decrypted_secret into token from vault.decrypted_secrets where name = 'routine_fire_token';
  if url is null or token is null then return; end if;
  select array_agg(issue_number order by issue_number) into waiting
    from feedback where needs_agent and issue_number is not null;
  if waiting is null then return; end if;
  if exists (select 1 from feedback where needs_agent and urgent and issue_number is not null)
     and (select count(*) from agent_fires where urgent and not failed and at > now() - interval '1 day') < 5
     and not exists (select 1 from agent_fires where at > now() - interval '2 minutes') then
    hurry := true; -- urgent: now, outside the 10 rounds
  elsif exists (select 1 from feedback where needs_agent and repair and issue_number is not null)
     and (select count(*) from agent_fires where repair and not failed and at > now() - interval '1 day') < 5
     and not exists (select 1 from agent_fires where at > now() - interval '2 minutes') then
    fix := true; -- an approved pull request is stuck: now, outside the 10 rounds
  else
    if exists (select 1 from agent_fires where not urgent and not repair and at > now() - interval '15 minutes') then return; end if;
    -- A wake-up the routine refused (failed, see feedback_retry) keeps the 15 minutes apart, but not a round.
    if (select count(*) from agent_fires where not urgent and not repair and not failed and at > now() - interval '1 day') >= 10 then return; end if;
  end if;
  insert into agent_fires (issues, urgent, repair, request) values (waiting, hurry, fix, net.http_post(
    url := url,
    headers := jsonb_build_object('Authorization', 'Bearer ' || token, 'anthropic-version', '2026-10-21',
                                  'Content-Type', 'application/json'),
    body := jsonb_build_object('text',
              case when hurry then 'URGENT (handle these first): '
                   when fix then 'REPAIR (a pull request of yours needs fixing; handle it first): ' else '' end ||
              'New messages on issues: ' ||
              array_to_string(array(select '#' || x from unnest(waiting) x), ', '))));
  update feedback set needs_agent = false, repair = false where issue_number = any (waiting);
end $function$;

CREATE OR REPLACE FUNCTION public.feedback_pipeline()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'net'
AS $function$
  select jsonb_build_object(
    'now', now(),
    'cap', 10,
    'cooldown_min', 15,
    'urgent_cap', 5,
    'repair_cap', 5,
    'fires_24h', (select count(*) from agent_fires where not urgent and not repair and not failed and at > now() - interval '1 day'),
    'repair_24h', (select count(*) from agent_fires where repair and at > now() - interval '1 day'),
    'urgent_24h', (select count(*) from agent_fires where urgent and at > now() - interval '1 day'),
    'oldest_24h', (select min(at) from agent_fires where not urgent and not repair and not failed and at > now() - interval '1 day'),
    'last_fire', (select max(at) from agent_fires where not urgent and not repair),
    'quick_runs', exists (select 1 from vault.secrets where name = 'routine_fire_token'),
    -- Did the last wake-up get through? (Refused when the Claude plan's allowance is used up.)
    'last_fire_status', (select r.status_code from agent_fires a join net._http_response r on r.id = a.request
                          order by a.at desc limit 1),
    'mine', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', f.id,
        'issue', f.issue_number,
        'waiting', f.needs_agent,
        'urgent', f.urgent,
        'last_look', (select max(a.at) from agent_fires a where f.issue_number = any (a.issues))))
      from feedback f where f.user_id = auth.uid()), '[]'::jsonb))
$function$;

create or replace function public.feedback_retry() returns void
language plpgsql security definer set search_path = public, extensions as $$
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
end $$;
revoke all on function public.feedback_retry() from public, anon, authenticated;
select cron.unschedule('manaledger-feedback-retry') where exists (select 1 from cron.job where jobname = 'manaledger-feedback-retry');
select cron.schedule('manaledger-feedback-retry', '*/5 * * * *', 'select public.feedback_retry()');

-- For the daily health check: only counts, so it may be public.
create or replace function public.feedback_stuck() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'reports_without_issue', (select count(*) from feedback where issue_number is null
                                and created_at between now() - interval '7 days' and now() - interval '1 hour'),
    'replies_not_delivered', (select count(*) from feedback_messages fm join feedback f on f.id = fm.feedback_id
                                where fm.author = 'user' and fm.delivered_at is null and f.issue_number is not null
                                  and fm.created_at between now() - interval '7 days' and now() - interval '1 hour'),
    'failed_wakes_24h', (select count(*) from agent_fires where failed and at > now() - interval '1 day'))
$$;
revoke all on function public.feedback_stuck() from public;
grant execute on function public.feedback_stuck() to anon, authenticated;

-- @verify
do $$ begin
  assert pg_get_functiondef('public.feedback_answer_to_github()'::regprocedure) like '%message_id%';
  assert pg_get_functiondef('public.agent_pump()'::regprocedure) like '%not failed%';
  assert exists (select 1 from cron.job where jobname = 'manaledger-feedback-retry');
  assert (public.feedback_stuck() ? 'reports_without_issue');
  assert (public.feedback_pipeline() ? 'fires_24h');
  assert not exists (select 1 from agent_fires where failed is null);
end $$;

-- @down
select cron.unschedule('manaledger-feedback-retry') where exists (select 1 from cron.job where jobname = 'manaledger-feedback-retry');
drop function if exists public.feedback_retry();
drop function if exists public.feedback_stuck();
drop function if exists public.agent_reply_delivered(text, bigint);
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
  update feedback set needs_agent = f.message !~* '(bitte ignorieren|live-test|testmeldung)', seen_at = now(), status = 'new' where id = f.id;
  if f.issue_number is not null then
    perform public.github_dispatch('feedback-reply.yml', jsonb_build_object(
      'issue', f.issue_number::text, 'nickname', public.nickname_of(f.user_id), 'message', new.body));
    if f.urgent then perform public.agent_pump(); end if;
  end if;
  return new;
end $function$;

CREATE OR REPLACE FUNCTION public.agent_pump()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare
  url text; token text; waiting int[]; hurry boolean := false; fix boolean := false;
begin
  select decrypted_secret into url from vault.decrypted_secrets where name = 'routine_fire_url';
  select decrypted_secret into token from vault.decrypted_secrets where name = 'routine_fire_token';
  if url is null or token is null then return; end if;
  select array_agg(issue_number order by issue_number) into waiting
    from feedback where needs_agent and issue_number is not null;
  if waiting is null then return; end if;
  if exists (select 1 from feedback where needs_agent and urgent and issue_number is not null)
     and (select count(*) from agent_fires where urgent and at > now() - interval '1 day') < 5
     and not exists (select 1 from agent_fires where at > now() - interval '2 minutes') then
    hurry := true; -- urgent: now, outside the 10 rounds
  elsif exists (select 1 from feedback where needs_agent and repair and issue_number is not null)
     and (select count(*) from agent_fires where repair and at > now() - interval '1 day') < 5
     and not exists (select 1 from agent_fires where at > now() - interval '2 minutes') then
    fix := true; -- an approved pull request is stuck: now, outside the 10 rounds
  else
    if exists (select 1 from agent_fires where not urgent and not repair and at > now() - interval '15 minutes') then return; end if;
    if (select count(*) from agent_fires where not urgent and not repair and at > now() - interval '1 day') >= 10 then return; end if;
  end if;
  insert into agent_fires (issues, urgent, repair, request) values (waiting, hurry, fix, net.http_post(
    url := url,
    headers := jsonb_build_object('Authorization', 'Bearer ' || token, 'anthropic-version', '2026-10-21',
                                  'Content-Type', 'application/json'),
    body := jsonb_build_object('text',
              case when hurry then 'URGENT (handle these first): '
                   when fix then 'REPAIR (a pull request of yours needs fixing; handle it first): ' else '' end ||
              'New messages on issues: ' ||
              array_to_string(array(select '#' || x from unnest(waiting) x), ', '))));
  update feedback set needs_agent = false, repair = false where issue_number = any (waiting);
end $function$;

CREATE OR REPLACE FUNCTION public.feedback_pipeline()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'net'
AS $function$
  select jsonb_build_object(
    'now', now(),
    'cap', 10,
    'cooldown_min', 15,
    'urgent_cap', 5,
    'repair_cap', 5,
    'fires_24h', (select count(*) from agent_fires where not urgent and not repair and at > now() - interval '1 day'),
    'repair_24h', (select count(*) from agent_fires where repair and at > now() - interval '1 day'),
    'urgent_24h', (select count(*) from agent_fires where urgent and at > now() - interval '1 day'),
    'oldest_24h', (select min(at) from agent_fires where not urgent and not repair and at > now() - interval '1 day'),
    'last_fire', (select max(at) from agent_fires where not urgent and not repair),
    'quick_runs', exists (select 1 from vault.secrets where name = 'routine_fire_token'),
    -- Did the last wake-up get through? (Refused when the Claude plan's allowance is used up.)
    'last_fire_status', (select r.status_code from agent_fires a join net._http_response r on r.id = a.request
                          order by a.at desc limit 1),
    'mine', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', f.id,
        'issue', f.issue_number,
        'waiting', f.needs_agent,
        'urgent', f.urgent,
        'last_look', (select max(a.at) from agent_fires a where f.issue_number = any (a.issues))))
      from feedback f where f.user_id = auth.uid()), '[]'::jsonb))
$function$;
alter table public.agent_fires drop column if exists failed;
alter table public.feedback_messages drop column if exists delivered_at;
alter table public.feedback_messages drop column if exists dispatched_at;
alter table public.feedback_messages drop column if exists dispatch_tries;
alter table public.feedback drop column if exists dispatched_at;
alter table public.feedback drop column if exists dispatch_tries;
