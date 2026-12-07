-- The wake-up text the feedback agent gets (agent_pump) in English, like everything else the agent
-- and the developer read: "New messages on issues: #10, #15", urgent ones first with "URGENT".
-- Same logic as 20261101T1800_urgent_and_pictures.sql, only the text changes.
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

-- @verify
do $$ begin
  assert pg_get_functiondef('public.agent_pump()'::regprocedure) like '%New messages on issues%';
end $$;

-- @down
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
    body := jsonb_build_object('text', case when hurry then 'DRINGEND (zuerst bearbeiten): ' else '' end ||
              'Neue Nachrichten zu den Issues: ' ||
              array_to_string(array(select '#' || x from unnest(waiting) x), ', '))));
  update feedback set needs_agent = false where issue_number = any (waiting);
end $$;
revoke all on function public.agent_pump() from public, anon, authenticated;
