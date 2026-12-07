-- Two paths that relied only on the agent following its rules (#132):
--   * Test reports were recognised by words anywhere in the message ("bitte ignorieren", "Live-Test",
--     "Testmeldung"), so a real message containing one never woke the agent. Now only a message that
--     starts with "Live-Test" or "Testmeldung" and carries a time stamp (as the live checks write them).
--   * Messages we start land in a user's inbox with a notification. Proposals: at most 1 per person
--     and 2 in all per round (13 days), the ideas round's own rule; forwarded chats: 10 a day per person.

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

CREATE OR REPLACE FUNCTION public.agent_propose(secret text, issue integer, source integer, title text, body text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare uid uuid; fid bigint;
begin
  if not public.agent_ok(secret) then raise exception 'forbidden'; end if;
  perform pg_advisory_xact_lock(hashtext('agent_propose'), issue);
  select id into fid from feedback where issue_number = issue;
  if fid is not null then return jsonb_build_object('id', fid, 'created', false); end if;
  select user_id into uid from feedback where issue_number = source;
  if uid is null then raise exception 'no conversation #%', source; end if;
  -- The ideas round's own rule, kept here too: 1 proposal per person and 2 in all per round (13 days).
  if (select count(*) from feedback where user_id = uid and kind = 'proposal' and created_at > now() - interval '13 days') >= 1
     or (select count(*) from feedback where kind = 'proposal' and created_at > now() - interval '13 days') >= 2 then
    raise exception 'PROPOSAL_LIMIT';
  end if;
  -- seen a moment before: the proposal counts as a new message for the user.
  insert into feedback (user_id, kind, message, issue_number, needs_agent, context, seen_at)
  values (uid, 'proposal', left(title, 5000), issue, false, jsonb_build_object('source', source), now() - interval '1 second')
  returning id into fid;
  if length(btrim(coalesce(body, ''))) > 0 then
    insert into feedback_messages (feedback_id, author, body, source) values (fid, 'dev', left(body, 5000), 'ai');
  end if;
  return jsonb_build_object('id', fid, 'created', true);
end $function$;

CREATE OR REPLACE FUNCTION public.agent_start(secret text, issue integer, source integer, kind text, message text, reply text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare uid uuid; fid bigint;
begin
  if not public.agent_ok(secret) then raise exception 'forbidden'; end if;
  if kind not in ('bug', 'wish', 'question') then raise exception 'kind %', kind; end if;
  perform pg_advisory_xact_lock(hashtext('agent_propose'), issue);
  select id into fid from feedback where issue_number = issue;
  if fid is not null then return jsonb_build_object('id', fid, 'created', false); end if;
  select user_id into uid from feedback where issue_number = source;
  if uid is null then raise exception 'no conversation #%', source; end if;
  -- Forwarded chat messages: at most 10 a day per person.
  if (select count(*) from feedback where user_id = uid and context ? 'channel' and created_at > now() - interval '1 day') >= 10 then
    raise exception 'CHAT_LIMIT';
  end if;
  -- seen a moment before: our reply counts as new for the user.
  insert into feedback (user_id, kind, message, issue_number, needs_agent, context, seen_at)
  values (uid, kind, left(message, 5000), issue, false, jsonb_build_object('source', source, 'channel', 'chat'), now() - interval '1 second')
  returning id into fid;
  if length(btrim(coalesce(reply, ''))) > 0 then
    insert into feedback_messages (feedback_id, author, body, source) values (fid, 'dev', left(reply, 5000), 'ai');
  end if;
  return jsonb_build_object('id', fid, 'created', true);
end $function$;

-- @verify
do $$ begin
  assert 'Mir fehlt eine Karte, bitte ignorieren falls doppelt' !~* '^\s*(live-test|testmeldung)\M[^\n]*[0-9]{6}';
  assert 'Live-Test Inbox 2 1793567000000: bitte ignorieren' ~* '^\s*(live-test|testmeldung)\M[^\n]*[0-9]{6}';
  assert 'Testmeldung 1793567000000: Foil' ~* '^\s*(live-test|testmeldung)\M[^\n]*[0-9]{6}';
  assert pg_get_functiondef('public.agent_propose(text,int,int,text,text)'::regprocedure) like '%PROPOSAL_LIMIT%';
  assert pg_get_functiondef('public.agent_start(text,int,int,text,text,text)'::regprocedure) like '%CHAT_LIMIT%';
  assert pg_get_functiondef('public.feedback_answer_to_github()'::regprocedure) like '%message_id%';
end $$;

-- @down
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
  new.needs_agent := new.message !~* '(bitte ignorieren|live-test|testmeldung)';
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
  update feedback set needs_agent = f.message !~* '(bitte ignorieren|live-test|testmeldung)', seen_at = now(), status = 'new' where id = f.id;
  if f.issue_number is not null then
    perform public.github_dispatch('feedback-reply.yml', jsonb_build_object(
      'issue', f.issue_number::text, 'nickname', public.nickname_of(f.user_id), 'message', new.body, 'message_id', new.id::text));
    if f.urgent then perform public.agent_pump(); end if;
  end if;
  return new;
end $function$;

CREATE OR REPLACE FUNCTION public.agent_propose(secret text, issue integer, source integer, title text, body text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
end $function$;

CREATE OR REPLACE FUNCTION public.agent_start(secret text, issue integer, source integer, kind text, message text, reply text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
end $function$;
