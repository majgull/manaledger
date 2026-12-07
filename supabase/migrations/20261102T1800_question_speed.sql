-- Questions answered sooner (the owner: "if there are ways to optimize the waking/response time of
-- questions that would be good"). Where the time went before the assistant even started:
--   * agent_pump ran every 5 minutes, and question wake-ups were 3 minutes apart: a follow-up right
--     after an answer waited up to 8 minutes. Now it runs every minute and the lane's wake-ups are 1
--     minute apart (still at most 20 a day), so a question waits at most about a minute;
--   * a question the assistant is answering right now isn't woken a second time (a follow-up waits
--     for that answer), and agent_answer leaves a follow-up that came after the assistant read the
--     conversation waiting (it used to clear it, and the follow-up was never answered);
--   * feedback_pipeline tells the app the new pace (pump_min, q_cooldown_min).
alter table public.feedback add column if not exists read_at timestamptz;

select cron.schedule('manaledger-agent-pump', '* * * * *', 'select public.agent_pump()');

CREATE OR REPLACE FUNCTION public.agent_pump()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare
  url text; token text; waiting int[]; hurry boolean := false; fix boolean := false;
  questions bigint[]; keys text; q_open boolean;
begin
  select decrypted_secret into url from vault.decrypted_secrets where name = 'routine_fire_url';
  select decrypted_secret into token from vault.decrypted_secrets where name = 'routine_fire_token';
  if url is null or token is null then return; end if;
  -- Questions have their own lane: answered within minutes (1 minute apart, 20 rounds a day), not
  -- behind fixes and wishes, and without waiting for their issue: the wake-up names each question by
  -- its id with its key (agent_question, agent_answer, agent_live). Only when the lane's 20 rounds are
  -- used up do questions wait for the main lane.
  q_open := (select count(*) from agent_fires where lane = 'questions' and not failed and at > now() - interval '1 day') < 20;
  -- Not one the assistant is answering right now (its newest wake-up went through, less than 10
  -- minutes ago or with a step in the last 5, and no answer or error since): a follow-up waits for
  -- that answer (agent_answer leaves it waiting), so two sessions never work on one question and the
  -- key the second one gets is still valid.
  select array_agg(f.id order by f.id) into questions
    from feedback f where f.needs_agent and f.kind = 'question' and not f.urgent and not f.repair
                      and (f.release_at is null or f.release_at <= now())
                      and not exists (
                        select 1 from agent_fires a left join net._http_response r on r.id = a.request
                         where a.lane = 'questions' and f.id = any (a.fids) and not a.failed
                           and (r.id is null or r.status_code between 200 and 299)
                           and a.at = (select max(a2.at) from agent_fires a2 where a2.lane = 'questions' and f.id = any (a2.fids))
                           and (a.at > now() - interval '10 minutes' or f.live_at > now() - interval '5 minutes')
                           and not coalesce(f.live_error_at > a.at, false)
                           and not exists (select 1 from feedback_messages m where m.feedback_id = f.id and m.author = 'dev'
                                                                              and not m.auto and m.created_at > a.at));
  if questions is not null and q_open
     and not exists (select 1 from agent_fires where lane = 'questions' and at > now() - interval '1 minute') then
    select string_agg('question ' || id || ' (key ' || live_key || ')', ', ' order by id) into keys
      from feedback where id = any (questions);
    insert into agent_fires (issues, fids, urgent, repair, lane, request) values (
      array(select issue_number from feedback where id = any (questions) and issue_number is not null), questions,
      false, false, 'questions', net.http_post(
      url := url,
      headers := jsonb_build_object('Authorization', 'Bearer ' || token, 'anthropic-version', '2026-10-21',
                                    'Content-Type', 'application/json'),
      body := jsonb_build_object('text', 'Questions (question lane): ' || keys)));
    update feedback set needs_agent = false where id = any (questions);
  end if;
  -- The main lane: everything else (and questions, once their lane's rounds are used up).
  select array_agg(issue_number order by issue_number) into waiting
    from feedback where needs_agent and issue_number is not null
                    and (not q_open or not (kind = 'question' and not urgent and not repair));
  if waiting is null then return; end if;
  if exists (select 1 from feedback where needs_agent and urgent and issue_number is not null)
     and (select count(*) from agent_fires where urgent and not failed and at > now() - interval '1 day') < 5
     and not exists (select 1 from agent_fires where lane = 'main' and at > now() - interval '2 minutes') then
    hurry := true; -- urgent: now, outside the 10 rounds
  elsif exists (select 1 from feedback where needs_agent and repair and issue_number is not null)
     and (select count(*) from agent_fires where repair and not failed and at > now() - interval '1 day') < 5
     and not exists (select 1 from agent_fires where lane = 'main' and at > now() - interval '2 minutes') then
    fix := true; -- an approved pull request is stuck: now, outside the 10 rounds
  else
    if exists (select 1 from agent_fires where lane = 'main' and not urgent and not repair and at > now() - interval '15 minutes') then return; end if;
    -- A wake-up the routine refused (failed, see feedback_retry) keeps the 15 minutes apart, but not a round.
    if (select count(*) from agent_fires where lane = 'main' and not urgent and not repair and not failed and at > now() - interval '1 day') >= 10 then return; end if;
  end if;
  insert into agent_fires (issues, urgent, repair, request) values (waiting, hurry, fix, net.http_post(
    url := url,
    headers := jsonb_build_object('Authorization', 'Bearer ' || token, 'anthropic-version', '2026-10-21',
                                  'Content-Type', 'application/json'),
    body := jsonb_build_object('text',
              case when hurry then 'URGENT (handle these first): '
                   when fix then 'REPAIR (a pull request of yours needs fixing; handle it first): ' else '' end ||
              'New messages on issues: ' ||
              (select string_agg('#' || f.issue_number ||
                                 case when f.kind = 'question' then ' (question ' || f.id || ', key ' || f.live_key || ')' else '' end,
                                 ', ' order by f.issue_number)
                 from feedback f where f.issue_number = any (waiting)))));
  update feedback set needs_agent = false, repair = false where issue_number = any (waiting);
end $function$;

CREATE OR REPLACE FUNCTION public.agent_live(question bigint, key text, step text)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare n int;
begin
  if step not in ('reading', 'data', 'web', 'thinking', 'writing') then return false; end if;
  -- read_at: when the assistant read the conversation (agent_answer: what came after it is unseen).
  update feedback set live = step, live_at = now(), read_at = case when step = 'reading' then now() else read_at end
   where id = question and live_key = key;
  get diagnostics n = row_count;
  return n > 0;
end $function$;

CREATE OR REPLACE FUNCTION public.agent_answer(question bigint, key text, body text, done boolean DEFAULT true)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare f feedback; mid bigint; unseen boolean;
begin
  select * into f from feedback where id = question and live_key = key;
  if not found or length(btrim(body)) = 0 then return null; end if;
  insert into feedback_messages (feedback_id, author, body, source) values (f.id, 'dev', left(body, 5000), 'ai') returning id into mid;
  -- A follow-up that came after the assistant read the conversation wasn't seen: it keeps waiting,
  -- so agent_pump wakes it again once this answer is in (with a new key).
  unseen := exists (select 1 from feedback_messages m where m.feedback_id = f.id and m.author = 'user'
                     and m.created_at > coalesce(f.read_at, (select max(a.at) from agent_fires a where f.id = any (a.fids)), now()));
  -- A new key for the next follow-up: this one has done its job (and can't be used again).
  update feedback set status = case when done and not unseen then 'done' else 'new' end, needs_agent = unseen,
                      live_key = gen_random_uuid()::text where id = f.id;
  if not exists (select 1 from inbox_watch w where w.user_id = f.user_id and w.at > now() - interval '30 seconds') then
    perform public.github_dispatch('feedback-push.yml', jsonb_build_object('feedback_id', f.id::text,
      'text', left(regexp_replace(regexp_replace(body, '\[\[[a-z]+:[^]]*\]\]', '', 'g'), '[*_`>#|]', '', 'g'), 300),
      'language', coalesce(f.context ->> 'language', 'de')));
  end if;
  return mid;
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
    'fires_24h', (select count(*) from agent_fires where lane = 'main' and not urgent and not repair and not failed and at > now() - interval '1 day'),
    -- The question lane (agent_pump): 20 rounds a day, 1 minute apart; agent_pump runs every minute.
    'q_cap', 20,
    'q_cooldown_min', 1,
    'pump_min', 1,
    'q_fires_24h', (select count(*) from agent_fires where lane = 'questions' and not failed and at > now() - interval '1 day'),
    'q_oldest_24h', (select min(at) from agent_fires where lane = 'questions' and not failed and at > now() - interval '1 day'),
    'q_last_fire', (select max(at) from agent_fires where lane = 'questions'),
    'repair_24h', (select count(*) from agent_fires where repair and at > now() - interval '1 day'),
    'urgent_24h', (select count(*) from agent_fires where urgent and at > now() - interval '1 day'),
    'oldest_24h', (select min(at) from agent_fires where lane = 'main' and not urgent and not repair and not failed and at > now() - interval '1 day'),
    'last_fire', (select max(at) from agent_fires where lane = 'main' and not urgent and not repair),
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
        'last_look', (select max(a.at) from agent_fires a where f.issue_number = any (a.issues) or f.id = any (a.fids))))
      from feedback f where f.user_id = auth.uid()), '[]'::jsonb))
$function$;

-- @verify
do $$ begin
  assert exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'feedback' and column_name = 'live_error_at'),
         'needs 20261102T1700_question_progress (feedback.live_error_at)';
  assert (select schedule from cron.job where jobname = 'manaledger-agent-pump') = '* * * * *';
  assert (public.feedback_pipeline() ->> 'pump_min') = '1';
  assert (select prosrc from pg_proc where oid = 'public.agent_answer(bigint,text,text,boolean)'::regprocedure) like '%unseen%';
  assert (select prosrc from pg_proc where oid = 'public.agent_answer(bigint,text,text,boolean)'::regprocedure) like '%''language''%';
end $$;

-- @down
select cron.schedule('manaledger-agent-pump', '*/5 * * * *', 'select public.agent_pump()');
CREATE OR REPLACE FUNCTION public.agent_pump()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare
  url text; token text; waiting int[]; hurry boolean := false; fix boolean := false;
  questions bigint[]; keys text; q_open boolean;
begin
  select decrypted_secret into url from vault.decrypted_secrets where name = 'routine_fire_url';
  select decrypted_secret into token from vault.decrypted_secrets where name = 'routine_fire_token';
  if url is null or token is null then return; end if;
  -- Questions have their own lane: answered within minutes (3 minutes apart, 20 rounds a day), not
  -- behind fixes and wishes, and without waiting for their issue: the wake-up names each question by
  -- its id with its key (agent_question, agent_answer, agent_live). Only when the lane's 20 rounds are
  -- used up do questions wait for the main lane.
  q_open := (select count(*) from agent_fires where lane = 'questions' and not failed and at > now() - interval '1 day') < 20;
  select array_agg(id order by id) into questions
    from feedback where needs_agent and kind = 'question' and not urgent and not repair
                    and (release_at is null or release_at <= now());
  if questions is not null and q_open
     and not exists (select 1 from agent_fires where lane = 'questions' and at > now() - interval '3 minutes') then
    select string_agg('question ' || id || ' (key ' || live_key || ')', ', ' order by id) into keys
      from feedback where id = any (questions);
    insert into agent_fires (issues, fids, urgent, repair, lane, request) values (
      array(select issue_number from feedback where id = any (questions) and issue_number is not null), questions,
      false, false, 'questions', net.http_post(
      url := url,
      headers := jsonb_build_object('Authorization', 'Bearer ' || token, 'anthropic-version', '2026-10-21',
                                    'Content-Type', 'application/json'),
      body := jsonb_build_object('text', 'Questions (question lane): ' || keys)));
    update feedback set needs_agent = false where id = any (questions);
  end if;
  -- The main lane: everything else (and questions, once their lane's rounds are used up).
  select array_agg(issue_number order by issue_number) into waiting
    from feedback where needs_agent and issue_number is not null
                    and (not q_open or not (kind = 'question' and not urgent and not repair));
  if waiting is null then return; end if;
  if exists (select 1 from feedback where needs_agent and urgent and issue_number is not null)
     and (select count(*) from agent_fires where urgent and not failed and at > now() - interval '1 day') < 5
     and not exists (select 1 from agent_fires where lane = 'main' and at > now() - interval '2 minutes') then
    hurry := true; -- urgent: now, outside the 10 rounds
  elsif exists (select 1 from feedback where needs_agent and repair and issue_number is not null)
     and (select count(*) from agent_fires where repair and not failed and at > now() - interval '1 day') < 5
     and not exists (select 1 from agent_fires where lane = 'main' and at > now() - interval '2 minutes') then
    fix := true; -- an approved pull request is stuck: now, outside the 10 rounds
  else
    if exists (select 1 from agent_fires where lane = 'main' and not urgent and not repair and at > now() - interval '15 minutes') then return; end if;
    -- A wake-up the routine refused (failed, see feedback_retry) keeps the 15 minutes apart, but not a round.
    if (select count(*) from agent_fires where lane = 'main' and not urgent and not repair and not failed and at > now() - interval '1 day') >= 10 then return; end if;
  end if;
  insert into agent_fires (issues, urgent, repair, request) values (waiting, hurry, fix, net.http_post(
    url := url,
    headers := jsonb_build_object('Authorization', 'Bearer ' || token, 'anthropic-version', '2026-10-21',
                                  'Content-Type', 'application/json'),
    body := jsonb_build_object('text',
              case when hurry then 'URGENT (handle these first): '
                   when fix then 'REPAIR (a pull request of yours needs fixing; handle it first): ' else '' end ||
              'New messages on issues: ' ||
              (select string_agg('#' || f.issue_number ||
                                 case when f.kind = 'question' then ' (question ' || f.id || ', key ' || f.live_key || ')' else '' end,
                                 ', ' order by f.issue_number)
                 from feedback f where f.issue_number = any (waiting)))));
  update feedback set needs_agent = false, repair = false where issue_number = any (waiting);
end $function$;

CREATE OR REPLACE FUNCTION public.agent_live(question bigint, key text, step text)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare n int;
begin
  if step not in ('reading', 'data', 'web', 'thinking', 'writing') then return false; end if;
  update feedback set live = step, live_at = now() where id = question and live_key = key;
  get diagnostics n = row_count;
  return n > 0;
end $function$;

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
    'fires_24h', (select count(*) from agent_fires where lane = 'main' and not urgent and not repair and not failed and at > now() - interval '1 day'),
    -- The question lane (agent_pump): 20 rounds a day, 3 minutes apart.
    'q_cap', 20,
    'q_cooldown_min', 3,
    'q_fires_24h', (select count(*) from agent_fires where lane = 'questions' and not failed and at > now() - interval '1 day'),
    'q_oldest_24h', (select min(at) from agent_fires where lane = 'questions' and not failed and at > now() - interval '1 day'),
    'q_last_fire', (select max(at) from agent_fires where lane = 'questions'),
    'repair_24h', (select count(*) from agent_fires where repair and at > now() - interval '1 day'),
    'urgent_24h', (select count(*) from agent_fires where urgent and at > now() - interval '1 day'),
    'oldest_24h', (select min(at) from agent_fires where lane = 'main' and not urgent and not repair and not failed and at > now() - interval '1 day'),
    'last_fire', (select max(at) from agent_fires where lane = 'main' and not urgent and not repair),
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
        'last_look', (select max(a.at) from agent_fires a where f.issue_number = any (a.issues) or f.id = any (a.fids))))
      from feedback f where f.user_id = auth.uid()), '[]'::jsonb))
$function$;
