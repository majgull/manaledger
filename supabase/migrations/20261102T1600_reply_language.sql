-- Replies in the person's language (the owner's wish, 2 Nov 2026). The assistant answers in the language they wrote in; the fixed texts
-- follow the app language they use (feedback.context.language, 'en' or 'de'):
--   * agent_question gives the question lane their app language (for a short "ok" or "nochmal");
--   * agent_answer passes it to feedback-push.yml (the notification's title);
--   * the notes for messages that wait for their turn (feedback_queue_note, feedback_answer_to_github)
--     and feedback_when (when the turn comes) have an English version.
create or replace function public.feedback_when(t timestamptz, lang text) returns text
language sql stable set search_path = public as $$
  select case when lang = 'en' then
           case (t at time zone 'Europe/Berlin')::date - (now() at time zone 'Europe/Berlin')::date
             when 0 then 'today at ' when 1 then 'tomorrow at '
             else 'on ' || to_char(t at time zone 'Europe/Berlin', 'FMMonth FMDD') || ' at ' end
           || to_char(t at time zone 'Europe/Berlin', 'HH24:MI')
         else public.feedback_when(t) end
$$;

CREATE OR REPLACE FUNCTION public.agent_question(question bigint, key text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select jsonb_build_object(
    'id', f.id, 'issue', f.issue_number, 'kind', f.kind, 'asked', f.created_at, 'status', f.status,
    'nickname', public.nickname_of(f.user_id), 'message', f.message, 'from', f.context ->> 'from',
    'language', coalesce(f.context ->> 'language', 'de'),
    'page', f.snapshot, 'data', f.data, 'screenshot', f.screenshot is not null,
    'conversation', coalesce((select jsonb_agg(jsonb_build_object('id', m.id, 'at', m.created_at, 'author', m.author, 'body', m.body, 'pictures', case when m.author = 'user' then m.images end) order by m.created_at, m.id)
                                from feedback_messages m where m.feedback_id = f.id and not m.auto), '[]'::jsonb))
    from feedback f where f.id = question and f.live_key = key
$function$;

CREATE OR REPLACE FUNCTION public.agent_answer(question bigint, key text, body text, done boolean DEFAULT true)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare f feedback; mid bigint;
begin
  select * into f from feedback where id = question and live_key = key;
  if not found or length(btrim(body)) = 0 then return null; end if;
  insert into feedback_messages (feedback_id, author, body, source) values (f.id, 'dev', left(body, 5000), 'ai') returning id into mid;
  -- A new key for the next follow-up: this one has done its job (and can't be used again).
  update feedback set status = case when done then 'done' else 'new' end, needs_agent = false,
                      live_key = gen_random_uuid()::text where id = f.id;
  if not exists (select 1 from inbox_watch w where w.user_id = f.user_id and w.at > now() - interval '30 seconds') then
    perform public.github_dispatch('feedback-push.yml', jsonb_build_object('feedback_id', f.id::text,
      'text', left(regexp_replace(regexp_replace(body, '\[\[[a-z]+:[^]]*\]\]', '', 'g'), '[*_`>#|]', '', 'g'), 300),
      'language', coalesce(f.context ->> 'language', 'de')));
  end if;
  return mid;
end $function$;

CREATE OR REPLACE FUNCTION public.feedback_queue_note()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if new.release_at is null or new.release_at <= now() then return new; end if;
  insert into feedback_messages (feedback_id, author, body, source, auto) values (new.id, 'dev',
    case when new.context ->> 'language' = 'en' then
      case when new.kind = 'question' then
        format('Thanks, your question is saved! Because you asked a lot just now (at most %s an hour and %s a day go out right away), its turn comes %s.',
               public.feedback_limit(new.user_id, 'questions_per_hour'), public.feedback_limit(new.user_id, 'questions_per_day'), public.feedback_when(new.release_at, 'en'))
      else
        format('Thanks, your message is saved! Because you sent a lot just now (at most %s an hour and %s a day go out right away), its turn comes %s. We''ll look at it then.',
               public.feedback_limit(new.user_id, 'reports_per_hour'), public.feedback_limit(new.user_id, 'reports_per_day'), public.feedback_when(new.release_at, 'en'))
      end
    else
      case when new.kind = 'question' then
        format('Danke, deine Frage ist gespeichert! Weil du gerade viele gestellt hast (sofort gehen höchstens %s pro Stunde und %s am Tag raus), kommt sie %s an die Reihe.',
               public.feedback_limit(new.user_id, 'questions_per_hour'), public.feedback_limit(new.user_id, 'questions_per_day'), public.feedback_when(new.release_at))
      else
        format('Danke, deine Nachricht ist gespeichert! Weil du gerade viele geschickt hast (sofort gehen höchstens %s pro Stunde und %s am Tag raus), kommt sie %s an die Reihe. Dann schauen wir sie uns an.',
               public.feedback_limit(new.user_id, 'reports_per_hour'), public.feedback_limit(new.user_id, 'reports_per_day'), public.feedback_when(new.release_at))
      end
    end,
    'ai', true);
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
      case when (select context ->> 'language' from feedback where id = new.feedback_id) = 'en' then
        format('Your answer is saved. Because you sent a lot today already (at most %s a day go out right away), it reaches us %s and we''ll look at it then.',
               public.feedback_limit((select user_id from feedback where id = new.feedback_id), 'answers_per_day'), public.feedback_when(new.release_at, 'en'))
      else
        format('Deine Antwort ist gespeichert. Weil du heute schon viele geschickt hast (sofort gehen höchstens %s am Tag raus), kommt sie %s bei uns an und wir schauen sie uns dann an.',
               public.feedback_limit((select user_id from feedback where id = new.feedback_id), 'answers_per_day'), public.feedback_when(new.release_at))
      end,
      'ai', true);
    return new;
  end if;
  select * into f from feedback where id = new.feedback_id;
  -- A new word from the user opens a finished conversation again (feedback-reply.yml reopens the issue).
  update feedback set needs_agent = f.message !~* '^\s*(live-test|testmeldung)\M[^\n]*[0-9]{6}', seen_at = now(), status = 'new' where id = f.id;
  -- A question's follow-up goes straight to the question lane (no GitHub workflow): it counts as
  -- delivered, and the assistant notes it on the issue with its answer.
  if f.kind = 'question' then
    update feedback_messages set delivered_at = now() where id = new.id;
    perform public.agent_pump();
    return new;
  end if;
  if f.issue_number is not null then
    perform public.github_dispatch('feedback-reply.yml', jsonb_build_object(
      'issue', f.issue_number::text, 'nickname', public.nickname_of(f.user_id), 'message', new.body, 'message_id', new.id::text));
    if f.urgent then perform public.agent_pump(); end if;
  end if;
  return new;
end $function$;

-- @verify
do $$ begin
  assert public.feedback_when(now() + interval '1 minute', 'en') ~ '^(today|tomorrow) at \d\d:\d\d$';
  assert public.feedback_when(now() + interval '1 minute', 'de') = public.feedback_when(now() + interval '1 minute');
  assert public.feedback_when(now() + interval '5 days', 'en') ~ '^on [A-Z][a-z]+ \d{1,2} at \d\d:\d\d$';
  assert (select prosrc from pg_proc where oid = 'public.agent_question(bigint,text)'::regprocedure) like '%''language''%';
  assert (select prosrc from pg_proc where oid = 'public.agent_answer(bigint,text,text,boolean)'::regprocedure) like '%''language''%';
  assert (select prosrc from pg_proc where oid = 'public.feedback_queue_note()'::regprocedure) like '%your question is saved%';
  assert (select prosrc from pg_proc where oid = 'public.feedback_answer_to_github()'::regprocedure) like '%Your answer is saved%';
end $$;

-- @down
CREATE OR REPLACE FUNCTION public.agent_question(question bigint, key text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select jsonb_build_object(
    'id', f.id, 'issue', f.issue_number, 'kind', f.kind, 'asked', f.created_at, 'status', f.status,
    'nickname', public.nickname_of(f.user_id), 'message', f.message, 'from', f.context ->> 'from',
    'page', f.snapshot, 'data', f.data, 'screenshot', f.screenshot is not null,
    'conversation', coalesce((select jsonb_agg(jsonb_build_object('id', m.id, 'at', m.created_at, 'author', m.author, 'body', m.body, 'pictures', case when m.author = 'user' then m.images end) order by m.created_at, m.id)
                                from feedback_messages m where m.feedback_id = f.id and not m.auto), '[]'::jsonb))
    from feedback f where f.id = question and f.live_key = key
$function$;

CREATE OR REPLACE FUNCTION public.agent_answer(question bigint, key text, body text, done boolean DEFAULT true)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare f feedback; mid bigint;
begin
  select * into f from feedback where id = question and live_key = key;
  if not found or length(btrim(body)) = 0 then return null; end if;
  insert into feedback_messages (feedback_id, author, body, source) values (f.id, 'dev', left(body, 5000), 'ai') returning id into mid;
  -- A new key for the next follow-up: this one has done its job (and can't be used again).
  update feedback set status = case when done then 'done' else 'new' end, needs_agent = false,
                      live_key = gen_random_uuid()::text where id = f.id;
  if not exists (select 1 from inbox_watch w where w.user_id = f.user_id and w.at > now() - interval '30 seconds') then
    perform public.github_dispatch('feedback-push.yml', jsonb_build_object('feedback_id', f.id::text,
      'text', left(regexp_replace(regexp_replace(body, '\[\[[a-z]+:[^]]*\]\]', '', 'g'), '[*_`>#|]', '', 'g'), 300)));
  end if;
  return mid;
end $function$;

CREATE OR REPLACE FUNCTION public.feedback_queue_note()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if new.release_at is null or new.release_at <= now() then return new; end if;
  insert into feedback_messages (feedback_id, author, body, source, auto) values (new.id, 'dev',
    case when new.kind = 'question' then
      format('Danke, deine Frage ist gespeichert! Weil du gerade viele gestellt hast (sofort gehen höchstens %s pro Stunde und %s am Tag raus), kommt sie %s an die Reihe.',
             public.feedback_limit(new.user_id, 'questions_per_hour'), public.feedback_limit(new.user_id, 'questions_per_day'), public.feedback_when(new.release_at))
    else
      format('Danke, deine Nachricht ist gespeichert! Weil du gerade viele geschickt hast (sofort gehen höchstens %s pro Stunde und %s am Tag raus), kommt sie %s an die Reihe. Dann schauen wir sie uns an.',
             public.feedback_limit(new.user_id, 'reports_per_hour'), public.feedback_limit(new.user_id, 'reports_per_day'), public.feedback_when(new.release_at))
    end,
    'ai', true);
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
      format('Deine Antwort ist gespeichert. Weil du heute schon viele geschickt hast (sofort gehen höchstens %s am Tag raus), kommt sie %s bei uns an und wir schauen sie uns dann an.',
             public.feedback_limit((select user_id from feedback where id = new.feedback_id), 'answers_per_day'), public.feedback_when(new.release_at)),
      'ai', true);
    return new;
  end if;
  select * into f from feedback where id = new.feedback_id;
  -- A new word from the user opens a finished conversation again (feedback-reply.yml reopens the issue).
  update feedback set needs_agent = f.message !~* '^\s*(live-test|testmeldung)\M[^\n]*[0-9]{6}', seen_at = now(), status = 'new' where id = f.id;
  -- A question's follow-up goes straight to the question lane (no GitHub workflow): it counts as
  -- delivered, and the assistant notes it on the issue with its answer.
  if f.kind = 'question' then
    update feedback_messages set delivered_at = now() where id = new.id;
    perform public.agent_pump();
    return new;
  end if;
  if f.issue_number is not null then
    perform public.github_dispatch('feedback-reply.yml', jsonb_build_object(
      'issue', f.issue_number::text, 'nickname', public.nickname_of(f.user_id), 'message', new.body, 'message_id', new.id::text));
    if f.urgent then perform public.agent_pump(); end if;
  end if;
  return new;
end $function$;

drop function if exists public.feedback_when(timestamptz, text);
