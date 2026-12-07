-- Questions and proposals in the feedback inbox.
--   * kind 'question': a user asks something (about the page, their cards, rules, strategy); the
--     feedback agent answers in the conversation (with web research where it helps).
--   * kind 'proposal': the ideas round (docs/agents/ideas-agent.md) proposes a feature to a user.
--     It opens a GitHub issue labelled "proposal" with "For: #<issue>" (a conversation of that user);
--     feedback-propose.yml calls agent_propose(), which puts the proposal into that user's inbox.
--     Proposals don't count toward the user's own limits (5 reports an hour, 10 a day).
--   * A follow-up from the user on a finished conversation opens it again (status 'new').

alter table public.feedback drop constraint if exists feedback_kind_check;
alter table public.feedback add constraint feedback_kind_check check (kind in ('bug', 'wish', 'question', 'proposal'));

-- A report that already has its issue (a proposal) doesn't get a second one.
create or replace function public.feedback_to_github() returns trigger
language plpgsql security definer set search_path = public, extensions as $$
declare ctx jsonb := coalesce(new.context, '{}'::jsonb) - 'email';
begin
  if new.issue_number is not null then
    new.needs_agent := false;
    return new;
  end if;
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

-- An answered question is closed (Erledigt, done); a follow-up from the user makes it open again.
create or replace function public.feedback_answer_to_github() returns trigger
language plpgsql security definer set search_path = public, extensions as $$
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
end $$;
revoke all on function public.feedback_answer_to_github() from public, anon, authenticated;

-- Proposals come from us: they don't use up the user's own limits.
create or replace function public.feedback_rate_limit() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.kind = 'proposal' then return new; end if;
  if new.user_id is null then
    raise exception 'FEEDBACK_RATE_LIMIT';
  end if;
  if (select count(*) from feedback where user_id = new.user_id and kind <> 'proposal' and created_at > now() - interval '1 hour') >= 5
     or (select count(*) from feedback where user_id = new.user_id and kind <> 'proposal' and created_at > now() - interval '1 day') >= 10
     or (select count(*) from feedback where kind <> 'proposal' and created_at > now() - interval '1 day') >= 50 then
    raise exception 'FEEDBACK_RATE_LIMIT';
  end if;
  return new;
end $$;
revoke all on function public.feedback_rate_limit() from public, anon, authenticated;

-- A proposal for the user behind conversation #source, as conversation #issue.
-- Returns {"id": …, "created": true}, or the existing id with "created": false when called again.
create or replace function public.agent_propose(secret text, issue int, source int, title text, body text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid; fid bigint;
begin
  if not public.agent_ok(secret) then raise exception 'forbidden'; end if;
  perform pg_advisory_xact_lock(hashtext('agent_propose'), issue);
  select id into fid from feedback where issue_number = issue;
  if fid is not null then return jsonb_build_object('id', fid, 'created', false); end if;
  select user_id into uid from feedback where issue_number = source;
  if uid is null then raise exception 'no conversation #%', source; end if;
  -- seen a moment before: the proposal counts as a new message for the user.
  insert into feedback (user_id, kind, message, issue_number, needs_agent, context, seen_at)
  values (uid, 'proposal', left(title, 5000), issue, false, jsonb_build_object('source', source), now() - interval '1 second')
  returning id into fid;
  if length(btrim(coalesce(body, ''))) > 0 then
    insert into feedback_messages (feedback_id, author, body, source) values (fid, 'dev', left(body, 5000), 'ai');
  end if;
  return jsonb_build_object('id', fid, 'created', true);
end $$;
revoke all on function public.agent_propose(text, int, int, text, text) from public, authenticated;
grant execute on function public.agent_propose(text, int, int, text, text) to anon;

-- @verify
do $$ begin
  assert to_regprocedure('public.agent_propose(text,int,int,text,text)') is not null;
  assert exists (select 1 from pg_constraint where conname = 'feedback_kind_check' and pg_get_constraintdef(oid) like '%proposal%');
  assert pg_get_functiondef('public.feedback_rate_limit()'::regprocedure) like '%proposal%';
  assert pg_get_functiondef('public.feedback_answer_to_github()'::regprocedure) like '%status = ''new''%';
  -- no other check on kind that would still refuse questions
  assert not exists (select 1 from pg_constraint where conrelid = 'public.feedback'::regclass and contype = 'c'
                       and pg_get_constraintdef(oid) like '%kind%' and pg_get_constraintdef(oid) not like '%question%');
end $$;

-- @down
drop function if exists public.agent_propose(text, int, int, text, text);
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
revoke all on function public.feedback_rate_limit() from public, anon, authenticated;

create or replace function public.feedback_to_github() returns trigger
language plpgsql security definer set search_path = public, extensions as $$
declare ctx jsonb := coalesce(new.context, '{}'::jsonb) - 'email';
begin
  new.needs_agent := new.message !~* '(bitte ignorieren|live-test|testmeldung)';
  new.urgent := new.urgent and new.kind = 'bug';
  ctx := ctx || jsonb_build_object('nickname', public.nickname_of(new.user_id), 'urgent', new.urgent,
                                   'screenshot', new.screenshot is not null, 'snapshot', new.snapshot is not null);
  new.github_request_id := public.github_dispatch('feedback-issue.yml', jsonb_build_object(
    'feedback_id', new.id::text, 'kind', new.kind, 'message', left(new.message, 5000), 'context', left(ctx::text, 20000)));
  return new;
end $$;
revoke all on function public.feedback_to_github() from public, anon, authenticated;
alter table public.feedback drop constraint if exists feedback_kind_check;
alter table public.feedback add constraint feedback_kind_check check (kind in ('bug', 'wish', 'question', 'proposal')) not valid;
