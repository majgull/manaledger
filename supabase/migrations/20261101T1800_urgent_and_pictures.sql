-- 1. 10 quick rounds a day instead of 6.
-- 2. "Dringend": a bug report marked urgent (something important doesn't work at all) wakes the
--    assistant at once, without waiting for the 5-minute check, and doesn't use up one of the 10
--    rounds; urgent rounds have their own cap of 5 a day.
-- 3. Every report wakes the assistant as soon as its issue exists (no waiting for the 5-minute
--    check), still at most once per 15 minutes; the 5-minute check catches the rest.
-- 4. Pictures in replies: the assistant's "after" screenshots ([[bild:name]] in a reply) are kept
--    with the reply, so the app can show "before" and "after" side by side.

alter table public.feedback add column if not exists urgent boolean not null default false;
alter table public.agent_fires add column if not exists urgent boolean not null default false;
alter table public.feedback_messages add column if not exists images jsonb;
alter table public.feedback_messages drop constraint if exists feedback_messages_images_size;
alter table public.feedback_messages add constraint feedback_messages_images_size check (coalesce(pg_column_size(images), 0) <= 2000000);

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

-- The issue exists: remember its number, hand over screenshot and page data, and wake the assistant.
create or replace function public.agent_link_issue(secret text, fid bigint, issue int)
returns table (screenshot text, snapshot jsonb)
language plpgsql security definer set search_path = public as $$
begin
  if not public.agent_ok(secret) then raise exception 'forbidden'; end if;
  update feedback set issue_number = issue where id = fid;
  perform public.agent_pump();
  return query select f.screenshot, f.snapshot from feedback f where f.id = fid;
end $$;

-- The issue says when a report is urgent.
create or replace function public.feedback_to_github() returns trigger
language plpgsql security definer set search_path = public, extensions as $$
declare ctx jsonb := coalesce(new.context, '{}'::jsonb) - 'email';
begin
  -- Test reports ("… bitte ignorieren") get an issue but don't wake the agent.
  new.needs_agent := new.message !~* '(bitte ignorieren|live-test|testmeldung)';
  new.urgent := new.urgent and new.kind = 'bug';
  ctx := ctx || jsonb_build_object('nickname', public.nickname_of(new.user_id), 'urgent', new.urgent,
                                   'screenshot', new.screenshot is not null, 'snapshot', new.snapshot is not null);
  new.github_request_id := public.github_dispatch('feedback-issue.yml', jsonb_build_object(
    'feedback_id', new.id::text, 'kind', new.kind, 'message', left(new.message, 5000), 'context', left(ctx::text, 20000)));
  return new;
end $$;
revoke all on function public.feedback_to_github() from public, anon, authenticated;

-- An answer in an urgent conversation is urgent too: wake the assistant right away.
create or replace function public.feedback_answer_to_github() returns trigger
language plpgsql security definer set search_path = public, extensions as $$
declare f feedback;
begin
  if new.author <> 'user' then return new; end if;
  select * into f from feedback where id = new.feedback_id;
  update feedback set needs_agent = f.message !~* '(bitte ignorieren|live-test|testmeldung)', seen_at = now() where id = f.id;
  if f.issue_number is not null then
    perform public.github_dispatch('feedback-reply.yml', jsonb_build_object(
      'issue', f.issue_number::text, 'nickname', public.nickname_of(f.user_id), 'message', new.body));
    if f.urgent then perform public.agent_pump(); end if;
  end if;
  return new;
end $$;
revoke all on function public.feedback_answer_to_github() from public, anon, authenticated;

-- A picture for a reply (from feedback-sync.yml, which assembles it from the issue's internal comments).
create or replace function public.agent_reply_image(secret text, comment_id bigint, name text, data text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.agent_ok(secret) then raise exception 'forbidden'; end if;
  if data !~ '^data:image/(jpeg|png|webp);base64,' or length(data) > 900000 or name !~ '^[a-z0-9._-]{1,60}$' then
    raise exception 'bad picture';
  end if;
  update feedback_messages set images = coalesce(images, '{}'::jsonb) || jsonb_build_object(name, data)
   where github_comment_id = comment_id;
end $$;
revoke all on function public.agent_reply_image(text, bigint, text, text) from public, authenticated;
grant execute on function public.agent_reply_image(text, bigint, text, text) to anon;

-- What the inbox shows: 10 rounds, urgent rounds apart.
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
revoke all on function public.feedback_pipeline() from public, anon;
grant execute on function public.feedback_pipeline() to authenticated;

-- @verify
do $$ begin
  assert (public.feedback_pipeline() ->> 'cap')::int = 10;
  assert to_regprocedure('public.agent_reply_image(text,bigint,text,text)') is not null;
  assert exists (select 1 from information_schema.columns where table_name = 'feedback' and column_name = 'urgent');
  assert exists (select 1 from information_schema.columns where table_name = 'feedback_messages' and column_name = 'images');
end $$;

-- @down
drop function if exists public.agent_reply_image(text, bigint, text, text);
create or replace function public.agent_pump() returns void
language plpgsql security definer set search_path = public, extensions as $$
declare
  url text; token text; waiting int[];
begin
  select decrypted_secret into url from vault.decrypted_secrets where name = 'routine_fire_url';
  select decrypted_secret into token from vault.decrypted_secrets where name = 'routine_fire_token';
  if url is null or token is null then return; end if;
  select array_agg(issue_number order by issue_number) into waiting
    from feedback where needs_agent and issue_number is not null;
  if waiting is null then return; end if;
  if exists (select 1 from agent_fires where at > now() - interval '15 minutes') then return; end if;
  if (select count(*) from agent_fires where at > now() - interval '1 day') >= 6 then return; end if;
  insert into agent_fires (issues, request) values (waiting, net.http_post(
    url := url,
    headers := jsonb_build_object('Authorization', 'Bearer ' || token, 'anthropic-version', '2026-10-21',
                                  'Content-Type', 'application/json'),
    body := jsonb_build_object('text', 'Neue Nachrichten zu den Issues: ' ||
              array_to_string(array(select '#' || x from unnest(waiting) x), ', '))));
  update feedback set needs_agent = false where issue_number = any (waiting);
end $$;
create or replace function public.agent_link_issue(secret text, fid bigint, issue int)
returns table (screenshot text, snapshot jsonb)
language plpgsql security definer set search_path = public as $$
begin
  if not public.agent_ok(secret) then raise exception 'forbidden'; end if;
  update feedback set issue_number = issue where id = fid;
  return query select f.screenshot, f.snapshot from feedback f where f.id = fid;
end $$;
-- Earlier versions of the functions that use the new columns, before the columns go.
create or replace function public.feedback_to_github() returns trigger
language plpgsql security definer set search_path = public, extensions as $$
declare ctx jsonb := coalesce(new.context, '{}'::jsonb) - 'email';
begin
  new.needs_agent := new.message !~* '(bitte ignorieren|live-test|testmeldung)';
  ctx := ctx || jsonb_build_object('nickname', public.nickname_of(new.user_id),
                                   'screenshot', new.screenshot is not null, 'snapshot', new.snapshot is not null);
  new.github_request_id := public.github_dispatch('feedback-issue.yml', jsonb_build_object(
    'feedback_id', new.id::text, 'kind', new.kind, 'message', left(new.message, 5000), 'context', left(ctx::text, 20000)));
  return new;
end $$;
create or replace function public.feedback_answer_to_github() returns trigger
language plpgsql security definer set search_path = public, extensions as $$
declare f feedback;
begin
  if new.author <> 'user' then return new; end if;
  select * into f from feedback where id = new.feedback_id;
  update feedback set needs_agent = f.message !~* '(bitte ignorieren|live-test|testmeldung)', seen_at = now() where id = f.id;
  if f.issue_number is not null then
    perform public.github_dispatch('feedback-reply.yml', jsonb_build_object(
      'issue', f.issue_number::text, 'nickname', public.nickname_of(f.user_id), 'message', new.body));
  end if;
  return new;
end $$;
create or replace function public.feedback_pipeline() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'now', now(), 'cap', 6, 'cooldown_min', 15,
    'fires_24h', (select count(*) from agent_fires where at > now() - interval '1 day'),
    'oldest_24h', (select min(at) from agent_fires where at > now() - interval '1 day'),
    'last_fire', (select max(at) from agent_fires),
    'quick_runs', exists (select 1 from vault.secrets where name = 'routine_fire_token'),
    'mine', coalesce((
      select jsonb_agg(jsonb_build_object('id', f.id, 'issue', f.issue_number, 'waiting', f.needs_agent,
        'last_look', (select max(a.at) from agent_fires a where f.issue_number = any (a.issues))))
      from feedback f where f.user_id = auth.uid()), '[]'::jsonb))
$$;
alter table public.feedback_messages drop constraint if exists feedback_messages_images_size;
alter table public.feedback_messages drop column if exists images;
alter table public.agent_fires drop column if exists urgent;
alter table public.feedback drop column if exists urgent;
