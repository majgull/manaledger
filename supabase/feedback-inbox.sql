-- Feedback as a conversation, privately:
--   * Nicknames: issues show "von <Spitzname>", never the e-mail address.
--   * Screenshot and page data stay in the database (no public links). The issue workflow
--     fetches them with the agent secret and attaches them to its run (private to the repo).
--   * Replies: comments on the GitHub issue show up in the app; answers from the app become
--     comments. New messages wake the feedback agent (a Claude scheduled task) with a cooldown
--     and a daily cap.
--
-- Secrets (vault):
--   feedback_agent_secret  random, created below; also stored as the GitHub secret FEEDBACK_AGENT_SECRET
--   routine_fire_url       https://api.anthropic.com/v1/claude_code/routines/trig_…/fire   (set by hand)
--   routine_fire_token     sk-ant-oat01-…                                                   (set by hand)
-- Without the two routine secrets nothing is fired; the daily run still picks everything up.

-- ---------------------------------------------------------------------------
-- Nicknames

create table if not exists public.profiles (
  user_id    uuid primary key default auth.uid() references auth.users on delete cascade,
  nickname   text not null check (length(btrim(nickname)) between 2 and 24),
  updated_at timestamptz not null default now()
);
alter table public.profiles enable row level security;
drop policy if exists "own profile" on public.profiles;
create policy "own profile" on public.profiles for all to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());

create or replace function public.nickname_of(uid uuid) returns text
language sql stable security definer set search_path = public as $$
  select coalesce((select nickname from profiles where user_id = uid), 'Nutzer-' || left(md5(coalesce(uid::text, '')), 4))
$$;
revoke all on function public.nickname_of(uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- Feedback rows: the sender can read their own; new columns for the conversation

alter table public.feedback add column if not exists snapshot jsonb;
alter table public.feedback add column if not exists issue_number int;
alter table public.feedback add column if not exists needs_agent boolean not null default true;
alter table public.feedback add column if not exists seen_at timestamptz not null default now();
alter table public.feedback drop constraint if exists feedback_snapshot_size;
alter table public.feedback add constraint feedback_snapshot_size check (coalesce(pg_column_size(snapshot), 0) <= 60000) not valid;
-- Reports from before the inbox were all handled by hand.
update public.feedback set needs_agent = false where issue_number is null and created_at < now() - interval '1 hour';

drop policy if exists "read own feedback" on public.feedback;
create policy "read own feedback" on public.feedback for select to authenticated using (user_id = auth.uid());

create table if not exists public.feedback_messages (
  id                bigint generated always as identity primary key,
  feedback_id       bigint not null references public.feedback on delete cascade,
  created_at        timestamptz not null default now(),
  author            text not null check (author in ('user', 'dev')),
  body              text not null check (length(body) between 1 and 5000),
  github_comment_id bigint unique
);
create index if not exists feedback_messages_fb on public.feedback_messages (feedback_id, created_at);
alter table public.feedback_messages enable row level security;
drop policy if exists "read own conversation" on public.feedback_messages;
create policy "read own conversation" on public.feedback_messages for select to authenticated
  using (exists (select 1 from public.feedback f where f.id = feedback_id and f.user_id = auth.uid()));
drop policy if exists "answer own conversation" on public.feedback_messages;
create policy "answer own conversation" on public.feedback_messages for insert to authenticated
  with check (author = 'user' and github_comment_id is null
              and exists (select 1 from public.feedback f where f.id = feedback_id and f.user_id = auth.uid()));

-- "Gelesen": the sender marks a conversation as read.
create or replace function public.feedback_seen(fid bigint) returns void
language sql security definer set search_path = public as $$
  update feedback set seen_at = now() where id = fid and user_id = auth.uid()
$$;
revoke all on function public.feedback_seen(bigint) from public, anon;
grant execute on function public.feedback_seen(bigint) to authenticated;

-- At most 20 answers a day per person.
create or replace function public.feedback_answer_limit() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.author = 'user' and (select count(*) from feedback_messages m join feedback f on f.id = m.feedback_id
       where f.user_id = auth.uid() and m.author = 'user' and m.created_at > now() - interval '1 day') >= 20 then
    raise exception 'FEEDBACK_RATE_LIMIT';
  end if;
  return new;
end $$;
revoke all on function public.feedback_answer_limit() from public, anon, authenticated;
drop trigger if exists feedback_answer_limit on public.feedback_messages;
create trigger feedback_answer_limit before insert on public.feedback_messages
  for each row execute function public.feedback_answer_limit();

-- ---------------------------------------------------------------------------
-- To GitHub: new reports (nickname, no screenshot link) and answers from the app

create or replace function public.github_dispatch(workflow text, inputs jsonb) returns bigint
language plpgsql security definer set search_path = public, extensions as $$
declare token text;
begin
  select decrypted_secret into token from vault.decrypted_secrets where name = 'github_feedback_token';
  if token is null then return null; end if;
  return net.http_post(
    url := 'https://api.github.com/repos/majgull/manaledger/actions/workflows/' || workflow || '/dispatches',
    headers := jsonb_build_object('Authorization', 'Bearer ' || token, 'Accept', 'application/vnd.github+json',
                                  'X-GitHub-Api-Version', '2022-11-28', 'User-Agent', 'manaledger-feedback'),
    body := jsonb_build_object('ref', 'main', 'inputs', inputs));
end $$;
revoke all on function public.github_dispatch(text, jsonb) from public, anon, authenticated;

create or replace function public.feedback_to_github() returns trigger
language plpgsql security definer set search_path = public, extensions as $$
declare ctx jsonb := coalesce(new.context, '{}'::jsonb) - 'email';
begin
  -- Test reports ("… bitte ignorieren") get an issue but don't wake the agent.
  new.needs_agent := new.message !~* '(bitte ignorieren|live-test|testmeldung)';
  ctx := ctx || jsonb_build_object('nickname', public.nickname_of(new.user_id),
                                   'screenshot', new.screenshot is not null, 'snapshot', new.snapshot is not null);
  new.github_request_id := public.github_dispatch('feedback-issue.yml', jsonb_build_object(
    'feedback_id', new.id::text, 'kind', new.kind, 'message', left(new.message, 5000), 'context', left(ctx::text, 20000)));
  return new;
end $$;
revoke all on function public.feedback_to_github() from public, anon, authenticated;

create or replace function public.feedback_answer_to_github() returns trigger
language plpgsql security definer set search_path = public, extensions as $$
declare f feedback;
begin
  if new.author <> 'user' then return new; end if;
  select * into f from feedback where id = new.feedback_id;
  -- Answers on test reports don't wake the agent either.
  update feedback set needs_agent = f.message !~* '(bitte ignorieren|live-test|testmeldung)', seen_at = now() where id = f.id;
  if f.issue_number is not null then
    perform public.github_dispatch('feedback-reply.yml', jsonb_build_object(
      'issue', f.issue_number::text, 'nickname', public.nickname_of(f.user_id), 'message', new.body));
  end if;
  return new;
end $$;
revoke all on function public.feedback_answer_to_github() from public, anon, authenticated;
drop trigger if exists feedback_answer_to_github on public.feedback_messages;
create trigger feedback_answer_to_github after insert on public.feedback_messages
  for each row execute function public.feedback_answer_to_github();

-- ---------------------------------------------------------------------------
-- From GitHub: the workflows call these with the agent secret

do $$ begin
  if not exists (select 1 from vault.secrets where name = 'feedback_agent_secret') then
    perform vault.create_secret(encode(extensions.gen_random_bytes(32), 'hex'), 'feedback_agent_secret');
  end if;
end $$;

create or replace function public.agent_ok(secret text) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(secret = (select decrypted_secret from vault.decrypted_secrets where name = 'feedback_agent_secret'), false)
$$;
revoke all on function public.agent_ok(text) from public, anon, authenticated;

-- The issue for a report exists: remember its number, hand over screenshot and page data.
create or replace function public.agent_link_issue(secret text, fid bigint, issue int)
returns table (screenshot text, snapshot jsonb)
language plpgsql security definer set search_path = public as $$
begin
  if not public.agent_ok(secret) then raise exception 'forbidden'; end if;
  update feedback set issue_number = issue where id = fid;
  return query select f.screenshot, f.snapshot from feedback f where f.id = fid;
end $$;

-- A comment on the issue (from the developer or the agent) becomes a reply in the app.
create or replace function public.agent_reply(secret text, issue int, comment_id bigint, body text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.agent_ok(secret) then raise exception 'forbidden'; end if;
  insert into feedback_messages (feedback_id, author, body, github_comment_id)
  select f.id, 'dev', left(agent_reply.body, 5000), comment_id from feedback f where f.issue_number = issue
  on conflict (github_comment_id) do update set body = excluded.body;
end $$;

-- Issue closed → "erledigt", reopened → open again.
create or replace function public.agent_status(secret text, issue int, done boolean)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.agent_ok(secret) then raise exception 'forbidden'; end if;
  update feedback set status = case when done then 'done' else 'new' end where issue_number = issue;
end $$;

revoke all on function public.agent_link_issue(text, bigint, int), public.agent_reply(text, int, bigint, text),
  public.agent_status(text, int, boolean) from public, authenticated;
grant execute on function public.agent_link_issue(text, bigint, int), public.agent_reply(text, int, bigint, text),
  public.agent_status(text, int, boolean) to anon;

-- ---------------------------------------------------------------------------
-- Waking the agent: every 5 minutes, if something waits; at most once per 15 minutes,
-- 6 times a day. Bursts of messages end up in one run.

create table if not exists public.agent_fires (
  at      timestamptz not null default now(),
  issues  int[] not null,
  request bigint
);
alter table public.agent_fires enable row level security; -- nobody reads it through the API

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
revoke all on function public.agent_pump() from public, anon, authenticated;

select cron.unschedule('manaledger-agent-pump') where exists (select 1 from cron.job where jobname = 'manaledger-agent-pump');
select cron.schedule('manaledger-agent-pump', '*/5 * * * *', 'select public.agent_pump()');

-- Old screenshots were public links; new ones stay in the table.
update storage.buckets set public = false where id = 'feedback';

-- Keep the database small: after 30 days the screenshot and page data go (the copy attached
-- to the GitHub run expires then too); the text and the conversation stay.
create or replace function public.feedback_tidy() returns void
language sql security definer set search_path = public as $$
  update feedback set screenshot = null, snapshot = null
   where created_at < now() - interval '30 days' and (screenshot is not null or snapshot is not null);
  delete from agent_fires where at < now() - interval '30 days';
$$;
revoke all on function public.feedback_tidy() from public, anon, authenticated;
select cron.unschedule('manaledger-feedback-tidy') where exists (select 1 from cron.job where jobname = 'manaledger-feedback-tidy');
select cron.schedule('manaledger-feedback-tidy', '41 4 * * *', 'select public.feedback_tidy()');
