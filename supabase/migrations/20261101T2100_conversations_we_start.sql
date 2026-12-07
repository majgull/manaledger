-- Conversations we start for a user about something they told us elsewhere (the owner forwards a
-- chat message): an issue labelled "chat" (+ "bug" / "wish" / "question") with "For: #<issue>",
-- the user's words as a quote and our German reply. feedback-propose.yml calls agent_start(),
-- which puts it into that user's inbox: their words as the message, our reply as the first answer.
-- These rows carry context.channel and, like proposals, don't use up the user's own limits.

create or replace function public.agent_start(secret text, issue int, source int, kind text, message text, reply text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid; fid bigint;
begin
  if not public.agent_ok(secret) then raise exception 'forbidden'; end if;
  if kind not in ('bug', 'wish', 'question') then raise exception 'kind %', kind; end if;
  perform pg_advisory_xact_lock(hashtext('agent_propose'), issue);
  select id into fid from feedback where issue_number = issue;
  if fid is not null then return jsonb_build_object('id', fid, 'created', false); end if;
  select user_id into uid from feedback where issue_number = source;
  if uid is null then raise exception 'no conversation #%', source; end if;
  -- seen a moment before: our reply counts as new for the user.
  insert into feedback (user_id, kind, message, issue_number, needs_agent, context, seen_at)
  values (uid, kind, left(message, 5000), issue, false, jsonb_build_object('source', source, 'channel', 'chat'), now() - interval '1 second')
  returning id into fid;
  if length(btrim(coalesce(reply, ''))) > 0 then
    insert into feedback_messages (feedback_id, author, body, source) values (fid, 'dev', left(reply, 5000), 'ai');
  end if;
  return jsonb_build_object('id', fid, 'created', true);
end $$;
revoke all on function public.agent_start(text, int, int, text, text, text) from public, authenticated;
grant execute on function public.agent_start(text, int, int, text, text, text) to anon;

-- Only what the user sent from the app counts toward their limits.
create or replace function public.feedback_rate_limit() returns trigger
language plpgsql security definer set search_path = public as $$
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
end $$;
revoke all on function public.feedback_rate_limit() from public, anon, authenticated;

-- @verify
do $$ begin
  assert to_regprocedure('public.agent_start(text,int,int,text,text,text)') is not null;
  assert pg_get_functiondef('public.feedback_rate_limit()'::regprocedure) like '%channel%';
end $$;

-- @down
drop function if exists public.agent_start(text, int, int, text, text, text);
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
