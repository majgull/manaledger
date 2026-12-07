-- Repairs skip the queue: when the merge bot (conflict, red tests, branch it may not update) or the
-- deploy check (a change broke the live app) wakes the feedback agent through agent_wake(), the
-- agent comes at once instead of waiting for one of the 10 daily rounds, with its own cap of 5 a
-- day and 2 minutes apart, like urgent bug reports. Finished work doesn't sit waiting.

alter table public.feedback add column if not exists repair boolean not null default false;
alter table public.agent_fires add column if not exists repair boolean not null default false;

create or replace function public.agent_wake(secret text, issue int)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.agent_ok(secret) then raise exception 'forbidden'; end if;
  update feedback set needs_agent = true, repair = true where issue_number = issue;
  perform public.agent_pump();
end $$;
revoke all on function public.agent_wake(text, int) from public, authenticated;
grant execute on function public.agent_wake(text, int) to anon;

create or replace function public.agent_pump() returns void
language plpgsql security definer set search_path = public, extensions as $$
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
end $$;
revoke all on function public.agent_pump() from public, anon, authenticated;

create or replace function public.feedback_pipeline() returns jsonb
language sql stable security definer set search_path = public, net as $$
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
$$;
-- @verify
do $$ begin
  assert pg_get_functiondef('public.agent_pump()'::regprocedure) like '%REPAIR%';
  assert pg_get_functiondef('public.agent_wake(text,int)'::regprocedure) like '%repair = true%';
  assert (public.feedback_pipeline() ->> 'repair_cap')::int = 5;
end $$;

-- @down
create or replace function public.agent_wake(secret text, issue int)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.agent_ok(secret) then raise exception 'forbidden'; end if;
  update feedback set needs_agent = true where issue_number = issue;
  perform public.agent_pump();
end $$;
revoke all on function public.agent_wake(text, int) from public, authenticated;
grant execute on function public.agent_wake(text, int) to anon;


create or replace function public.agent_pump() returns void
language plpgsql security definer set search_path = public, extensions as $$
declare
  url text; token text; waiting int[]; hurry boolean := false;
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
  else
    if exists (select 1 from agent_fires where not urgent and at > now() - interval '15 minutes') then return; end if;
    if (select count(*) from agent_fires where not urgent and at > now() - interval '1 day') >= 10 then return; end if;
  end if;
  insert into agent_fires (issues, urgent, request) values (waiting, hurry, net.http_post(
    url := url,
    headers := jsonb_build_object('Authorization', 'Bearer ' || token, 'anthropic-version', '2026-10-21',
                                  'Content-Type', 'application/json'),
    body := jsonb_build_object('text', case when hurry then 'URGENT (handle these first): ' else '' end ||
              'New messages on issues: ' ||
              array_to_string(array(select '#' || x from unnest(waiting) x), ', '))));
  update feedback set needs_agent = false where issue_number = any (waiting);
end $$;
revoke all on function public.agent_pump() from public, anon, authenticated;


create or replace function public.feedback_pipeline() returns jsonb
language sql stable security definer set search_path = public, net as $$
  select jsonb_build_object(
    'now', now(),
    'cap', 10,
    'cooldown_min', 15,
    'urgent_cap', 5,
    'fires_24h', (select count(*) from agent_fires where not urgent and at > now() - interval '1 day'),
    'urgent_24h', (select count(*) from agent_fires where urgent and at > now() - interval '1 day'),
    'oldest_24h', (select min(at) from agent_fires where not urgent and at > now() - interval '1 day'),
    'last_fire', (select max(at) from agent_fires where not urgent),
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
$$;
alter table public.agent_fires drop column if exists repair;
alter table public.feedback drop column if exists repair;
