-- The question lane: questions are answered within minutes by the assistant on a lane of their
-- own, straight through the database (no GitHub workflow per answer: no Actions minutes, and the
-- person's data never goes to GitHub), can bring the person's game data, count against limits of
-- their own, and show live what the assistant is doing (docs/agents/question-agent.md,
-- docs/decisions.md). The issue stays as the record (made once; answers are noted on it).
--   * feedback.data: the person's game data sent with a question ("Mit meinen Daten": folders,
--     decks, cards with prices; no account details). Only in the database, read by the assistant
--     with the question's key (agent_question), deleted 7 days later (pg_cron).
--   * agent_question / agent_answer: the assistant reads a question (conversation, page data, game
--     data) and answers it with the key from its wake-up; a phone notification only goes out when the
--     person isn't watching the conversation (feedback_live keeps inbox_watch).
--   * A follow-up on a question doesn't go through GitHub either: it wakes the question lane.
--   * Limits: questions count on their own (feedback_slot lane 'question'; 10 an hour, 30 a day, or
--     the person's own report limits), bugs and wishes together as before.
--   * agent_pump: questions wake the assistant on lane 'questions' (3 minutes apart, 20 rounds a
--     day), the wake-up names each issue with its live key; the main lane counts only its own rounds.
--   * Live status: agent_live(issue, key, step) sets reading / data / web / thinking / writing;
--     feedback_live() lets the app follow it; a reply clears it.

alter table public.feedback add column if not exists data jsonb;
alter table public.feedback drop constraint if exists feedback_data_size;
alter table public.feedback add constraint feedback_data_size check (coalesce(pg_column_size(data), 0) <= 3000000) not valid;
alter table public.feedback add column if not exists live text check (live in ('reading', 'data', 'web', 'thinking', 'writing'));
alter table public.feedback add column if not exists live_at timestamptz;
alter table public.feedback add column if not exists live_key text not null default gen_random_uuid()::text;
alter table public.agent_fires add column if not exists lane text not null default 'main' check (lane in ('main', 'questions'));
alter table public.agent_fires add column if not exists fids bigint[];
-- When the person last watched their inbox wait for an answer (feedback_live): no phone notification then.
create table if not exists public.inbox_watch (
  user_id uuid primary key references auth.users on delete cascade,
  at timestamptz not null default now()
);
alter table public.inbox_watch enable row level security;
-- No access rules: only the database's own functions use it.
alter table public.feedback_limits add column if not exists questions_per_hour int check (questions_per_hour between 1 and 100);
alter table public.feedback_limits add column if not exists questions_per_day int check (questions_per_day between 1 and 500);

CREATE OR REPLACE FUNCTION public.feedback_limit(uid uuid, what text)
 RETURNS integer
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select case what
           when 'reports_per_hour' then coalesce(l.reports_per_hour, 10)
           when 'reports_per_day'  then coalesce(l.reports_per_day, 30)
           when 'questions_per_hour' then coalesce(l.questions_per_hour, l.reports_per_hour, 10)
           when 'questions_per_day'  then coalesce(l.questions_per_day, l.reports_per_day, 30)
           when 'answers_per_day'  then coalesce(l.answers_per_day, 40)
           when 'uploads_per_day'  then coalesce(l.uploads_per_day, 10)
         end
    from (select 1) one left join feedback_limits l on l.user_id = uid
$function$;

CREATE OR REPLACE FUNCTION public.feedback_slot(uid uuid, what text)
 RETURNS timestamp with time zone
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  t timestamptz := now();
  mine timestamptz[];
  everyone timestamptz[] := '{}';
  n int; earliest timestamptz;
  per_hour int := public.feedback_limit(uid, case what when 'question' then 'questions_per_hour' else 'reports_per_hour' end);
  per_day int := public.feedback_limit(uid, case what when 'question' then 'questions_per_day' else 'reports_per_day' end);
  answers int := public.feedback_limit(uid, 'answers_per_day');
  own boolean := exists (select 1 from feedback_limits where user_id = uid);
begin
  -- Questions count on their own (lane 'question'), bugs and wishes together (lane 'report').
  if what in ('report', 'question') then
    select coalesce(array_agg(x order by x), '{}') into mine from (
      select coalesce(release_at, created_at) x from feedback
       where user_id = uid and kind <> 'proposal' and (kind = 'question') = (what = 'question') and not coalesce(context ? 'channel', false)
         and coalesce(release_at, created_at) > now() - interval '1 day') s;
    select coalesce(array_agg(x order by x), '{}') into everyone from (
      select coalesce(release_at, created_at) x from feedback
       where kind <> 'proposal' and (kind = 'question') = (what = 'question') and not coalesce(context ? 'channel', false)
         and not exists (select 1 from feedback_limits l where l.user_id = feedback.user_id)
         and coalesce(release_at, created_at) > now() - interval '1 day') s;
  else
    select coalesce(array_agg(x order by x), '{}') into mine from (
      select coalesce(m.release_at, m.created_at) x from feedback_messages m join feedback f on f.id = m.feedback_id
       where f.user_id = uid and m.author = 'user' and coalesce(m.release_at, m.created_at) > now() - interval '1 day') s;
  end if;
  -- First come, first served: not before the last one still waiting.
  if coalesce(array_length(mine, 1), 0) > 0 and mine[array_length(mine, 1)] > t then t := mine[array_length(mine, 1)]; end if;
  loop
    if what in ('report', 'question') then
      select count(*), min(x) into n, earliest from unnest(mine) x where x > t - interval '1 hour' and x <= t;
      if n >= per_hour then t := earliest + interval '1 hour'; continue; end if;
      select count(*), min(x) into n, earliest from unnest(mine) x where x > t - interval '1 day' and x <= t;
      if n >= per_day then t := earliest + interval '1 day'; continue; end if;
      select count(*), min(x) into n, earliest from unnest(everyone) x where x > t - interval '1 day' and x <= t;
      if n >= 50 and not own then t := earliest + interval '1 day'; continue; end if;
    else
      select count(*), min(x) into n, earliest from unnest(mine) x where x > t - interval '1 day' and x <= t;
      if n >= answers then t := earliest + interval '1 day'; continue; end if;
    end if;
    exit;
  end loop;
  if t <= now() then return now(); end if;
  return date_bin('5 minutes', t + interval '299 seconds', timestamptz '2000-01-01 00:00+00');
end $function$;

CREATE OR REPLACE FUNCTION public.feedback_rate_limit()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare slot timestamptz;
begin
  if new.kind = 'proposal' or new.context ? 'channel' then return new; end if;
  if new.user_id is null then
    raise exception 'FEEDBACK_RATE_LIMIT';
  end if;
  -- Nothing is refused: over the limits a report waits for its turn (feedback_retry sends it then).
  slot := public.feedback_slot(new.user_id, case when new.kind = 'question' then 'question' else 'report' end);
  if slot > now() then
    -- Against a runaway device: at most 30 waiting per person.
    if (select count(*) from feedback where user_id = new.user_id and release_at > now()) >= 30 then
      raise exception 'FEEDBACK_RATE_LIMIT';
    end if;
    new.release_at := slot;
  end if;
  return new;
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
  -- Waiting for its turn (over the limits): feedback_retry sends it when the time comes.
  if new.release_at > now() then return new; end if;
  ctx := ctx || jsonb_build_object('nickname', public.nickname_of(new.user_id), 'urgent', new.urgent,
                                   'screenshot', new.screenshot is not null, 'snapshot', new.snapshot is not null,
                                   'data', new.data is not null);
  new.github_request_id := public.github_dispatch('feedback-issue.yml', jsonb_build_object(
    'feedback_id', new.id::text, 'kind', new.kind, 'message', left(new.message, 5000), 'context', left(ctx::text, 20000)));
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

CREATE OR REPLACE FUNCTION public.feedback_my_limits()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  uid uuid := auth.uid();
  own boolean;
begin
  if uid is null then return null; end if;
  own := exists (select 1 from feedback_limits where user_id = uid);
  return jsonb_build_object(
    'now', now(),
    'reports', jsonb_build_object(
      'per_hour', public.feedback_limit(uid, 'reports_per_hour'),
      'per_day', public.feedback_limit(uid, 'reports_per_day'),
      'last_hour', (select count(*) from feedback where user_id = uid and kind in ('bug', 'wish') and not coalesce(context ? 'channel', false)
                      and coalesce(release_at, created_at) between now() - interval '1 hour' and now()),
      'last_day', (select count(*) from feedback where user_id = uid and kind in ('bug', 'wish') and not coalesce(context ? 'channel', false)
                     and coalesce(release_at, created_at) between now() - interval '1 day' and now()),
      'waiting', (select count(*) from feedback where user_id = uid and kind <> 'question' and release_at > now()),
      'next_turn', public.feedback_slot(uid, 'report')),
    'questions', jsonb_build_object(
      'per_hour', public.feedback_limit(uid, 'questions_per_hour'),
      'per_day', public.feedback_limit(uid, 'questions_per_day'),
      'last_hour', (select count(*) from feedback where user_id = uid and kind = 'question' and not coalesce(context ? 'channel', false)
                      and coalesce(release_at, created_at) between now() - interval '1 hour' and now()),
      'last_day', (select count(*) from feedback where user_id = uid and kind = 'question' and not coalesce(context ? 'channel', false)
                     and coalesce(release_at, created_at) between now() - interval '1 day' and now()),
      'waiting', (select count(*) from feedback where user_id = uid and kind = 'question' and release_at > now()),
      'next_turn', public.feedback_slot(uid, 'question')),
    'answers', jsonb_build_object(
      'per_day', public.feedback_limit(uid, 'answers_per_day'),
      'last_day', (select count(*) from feedback_messages m join feedback f on f.id = m.feedback_id
                     where f.user_id = uid and m.author = 'user' and coalesce(m.release_at, m.created_at) between now() - interval '1 day' and now()),
      'waiting', (select count(*) from feedback_messages m join feedback f on f.id = m.feedback_id
                    where f.user_id = uid and m.author = 'user' and m.release_at > now()),
      'next_turn', public.feedback_slot(uid, 'answer')),
    'shares', jsonb_build_object(
      'per_day', 10,
      'last_day', (select count(*) from feedback_shares s join feedback f on f.id = s.feedback_id
                     where f.user_id = uid and s.created_at > now() - interval '1 day')),
    'waiting_next', least(
      (select min(release_at) from feedback where user_id = uid and release_at > now()),
      (select min(m.release_at) from feedback_messages m join feedback f on f.id = m.feedback_id where f.user_id = uid and m.release_at > now())),
    'waiting_max', 30,
    -- Everyone's reports together (the person's own limits don't use it up: then null).
    'everyone', case when own then null else jsonb_build_object(
      'per_day', 50,
      'last_day', (select count(*) from feedback f where f.kind in ('bug', 'wish') and not coalesce(f.context ? 'channel', false)
                     and not exists (select 1 from feedback_limits l where l.user_id = f.user_id)
                     and coalesce(f.release_at, f.created_at) between now() - interval '1 day' and now())) end);
end $function$;

-- The assistant on the question lane works with one question's key from its wake-up (agent_pump):
-- it can read that question, say what it is doing, and answer it; nothing else.
create or replace function public.agent_live(question bigint, key text, step text) returns boolean
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if step not in ('reading', 'data', 'web', 'thinking', 'writing') then return false; end if;
  update feedback set live = step, live_at = now() where id = question and live_key = key;
  get diagnostics n = row_count;
  return n > 0;
end $$;
revoke all on function public.agent_live(bigint, text, text) from public;
grant execute on function public.agent_live(bigint, text, text) to anon, authenticated;

-- The question with its conversation, the page it came from and the person's game data.
create or replace function public.agent_question(question bigint, key text) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'id', f.id, 'issue', f.issue_number, 'kind', f.kind, 'asked', f.created_at, 'status', f.status,
    'nickname', public.nickname_of(f.user_id), 'message', f.message, 'from', f.context ->> 'from',
    'page', f.snapshot, 'data', f.data, 'screenshot', f.screenshot is not null,
    'conversation', coalesce((select jsonb_agg(jsonb_build_object('at', m.created_at, 'author', m.author, 'body', m.body) order by m.created_at, m.id)
                                from feedback_messages m where m.feedback_id = f.id and not m.auto), '[]'::jsonb))
    from feedback f where f.id = question and f.live_key = key
$$;
revoke all on function public.agent_question(bigint, text) from public;
grant execute on function public.agent_question(bigint, text) to anon, authenticated;

-- The answer, straight into the conversation (no GitHub workflow): done closes it ("Erledigt"). A
-- phone notification goes out only when the person isn't watching their inbox right now.
create or replace function public.agent_answer(question bigint, key text, body text, done boolean default true) returns bigint
language plpgsql security definer set search_path = public as $$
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
end $$;
revoke all on function public.agent_answer(bigint, text, text, boolean) from public;
grant execute on function public.agent_answer(bigint, text, text, boolean) to anon, authenticated;

-- For feedback-push.yml: where the person gets phone notifications.
create or replace function public.agent_push_targets_for(secret text, question bigint)
returns table (endpoint text, p256dh text, auth text)
language plpgsql security definer set search_path = public as $$
begin
  if not public.agent_ok(secret) then raise exception 'forbidden'; end if;
  return query select p.endpoint, p.p256dh, p.auth from push_subscriptions p join feedback f on f.user_id = p.user_id where f.id = question;
end $$;
revoke all on function public.agent_push_targets_for(text, bigint) from public, authenticated;
grant execute on function public.agent_push_targets_for(text, bigint) to anon;

-- A new question wakes the question lane at once (not only when its issue exists).
create or replace function public.feedback_question_wake() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.kind = 'question' and new.needs_agent and (new.release_at is null or new.release_at <= now()) then perform public.agent_pump(); end if;
  return new;
end $$;
revoke all on function public.feedback_question_wake() from public, anon, authenticated;
drop trigger if exists feedback_question_wake on public.feedback;
create trigger feedback_question_wake after insert on public.feedback for each row execute function public.feedback_question_wake();

-- Game data sent with questions stays 7 days, then it is deleted (the answer is given by then).
select cron.schedule('feedback-data-7-days', '23 3 * * *',
  $$update public.feedback set data = null where data is not null and created_at < now() - interval '7 days'$$);

-- For the app, while it waits for an answer: what the assistant does right now, and the newest reply.
-- Asking also says the person is watching (no phone notification for an answer they see come in).
create or replace function public.feedback_live() returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is not null then
    insert into inbox_watch (user_id, at) values (auth.uid(), now()) on conflict (user_id) do update set at = now();
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object(
           'id', f.id,
           'live', case when f.live_at > now() - interval '15 minutes' then f.live end,
           'live_at', f.live_at,
           'last_reply', (select max(m.created_at) from feedback_messages m where m.feedback_id = f.id and m.author = 'dev' and not m.auto))), '[]'::jsonb)
    from feedback f
   where f.user_id = auth.uid() and f.created_at > now() - interval '30 days');
end $$;
revoke all on function public.feedback_live() from public, anon;
grant execute on function public.feedback_live() to authenticated;

-- A reply (not an automatic note) ends the live status.
create or replace function public.feedback_live_clear() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.author = 'dev' and not new.auto then update feedback set live = null where id = new.feedback_id and live is not null; end if;
  return new;
end $$;
revoke all on function public.feedback_live_clear() from public, anon, authenticated;
drop trigger if exists feedback_live_clear on public.feedback_messages;
create trigger feedback_live_clear after insert on public.feedback_messages for each row execute function public.feedback_live_clear();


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

-- Released follow-ups to questions stay in the database; a refused question-lane wake-up is tried again.
CREATE OR REPLACE FUNCTION public.feedback_retry()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare f record; m record; a record; ctx jsonb;
begin
  -- Reports and answers whose turn has come (they waited because of the limits): send them now.
  for f in select * from feedback
            where release_at <= now() and issue_number is null and dispatched_at is null and dispatch_tries = 0
              and release_at > now() - interval '2 days'
            order by release_at, id limit 20 loop
    ctx := (coalesce(f.context, '{}'::jsonb) - 'email') || jsonb_build_object('nickname', public.nickname_of(f.user_id),
             'urgent', f.urgent, 'screenshot', f.screenshot is not null, 'snapshot', f.snapshot is not null, 'data', f.data is not null);
    update feedback set github_request_id = public.github_dispatch('feedback-issue.yml', jsonb_build_object(
             'feedback_id', f.id::text, 'kind', f.kind, 'message', left(f.message, 5000), 'context', left(ctx::text, 20000))),
           dispatched_at = now()
     where id = f.id;
  end loop;
  for m in select fm.id, fm.body, fm.feedback_id, fb.issue_number, fb.user_id, fb.message, fb.kind from feedback_messages fm join feedback fb on fb.id = fm.feedback_id
            where fm.author = 'user' and fm.release_at <= now() and fm.dispatched_at is null and fm.delivered_at is null
              and fm.dispatch_tries = 0 and (fb.issue_number is not null or fb.kind = 'question') and fm.release_at > now() - interval '2 days'
            order by fm.release_at, fm.id limit 20 loop
    update feedback set needs_agent = m.message !~* '^\s*(live-test|testmeldung)\M[^\n]*[0-9]{6}', status = 'new' where id = m.feedback_id;
    -- A question's follow-up stays in the database: the question lane picks it up (agent_pump, every 5 minutes).
    if m.kind = 'question' then
      update feedback_messages set delivered_at = now() where id = m.id;
      continue;
    end if;
    perform public.github_dispatch('feedback-reply.yml', jsonb_build_object(
      'issue', m.issue_number::text, 'nickname', public.nickname_of(m.user_id), 'message', m.body, 'message_id', m.id::text));
    update feedback_messages set dispatched_at = now() where id = m.id;
  end loop;
  -- Reports that didn't become an issue: send again, waiting 15 min × 2^tries since the last send.
  for f in select * from feedback
            where issue_number is null and coalesce(release_at, created_at) between now() - interval '2 days' and now() and dispatch_tries < 6
              and coalesce(dispatched_at, created_at) < now() - interval '15 minutes' * power(2, dispatch_tries)
            order by id limit 20 loop
    ctx := (coalesce(f.context, '{}'::jsonb) - 'email') || jsonb_build_object('nickname', public.nickname_of(f.user_id),
             'urgent', f.urgent, 'screenshot', f.screenshot is not null, 'snapshot', f.snapshot is not null, 'data', f.data is not null);
    update feedback set github_request_id = public.github_dispatch('feedback-issue.yml', jsonb_build_object(
             'feedback_id', f.id::text, 'kind', f.kind, 'message', left(f.message, 5000), 'context', left(ctx::text, 20000))),
           dispatch_tries = dispatch_tries + 1, dispatched_at = now()
     where id = f.id;
  end loop;
  -- The user's replies the issue didn't get (once their report has one).
  for m in select fm.id, fm.body, fb.issue_number, fb.user_id from feedback_messages fm join feedback fb on fb.id = fm.feedback_id
            where fm.author = 'user' and fm.delivered_at is null and fb.issue_number is not null
              and coalesce(fm.release_at, fm.created_at) between now() - interval '2 days' and now() and fm.dispatch_tries < 6
              and coalesce(fm.dispatched_at, fm.created_at) < now() - interval '15 minutes' * power(2, fm.dispatch_tries)
            order by fm.id limit 20 loop
    perform public.github_dispatch('feedback-reply.yml', jsonb_build_object(
      'issue', m.issue_number::text, 'nickname', public.nickname_of(m.user_id), 'message', m.body, 'message_id', m.id::text));
    update feedback_messages set dispatch_tries = dispatch_tries + 1, dispatched_at = now() where id = m.id;
  end loop;
  -- Wake-ups the routine refused (not 2xx) or didn't answer within 10 minutes: their messages wait again.
  for a in select af.request, af.issues, af.fids from agent_fires af left join net._http_response r on r.id = af.request
            where af.failed is false and af.at between now() - interval '6 hours' and now() - interval '2 minutes'
              and ((r.id is null and af.at < now() - interval '10 minutes')
                   or r.timed_out or r.error_msg is not null or r.status_code not between 200 and 299) loop
    update agent_fires set failed = true where request = a.request;
    update feedback set needs_agent = true where issue_number = any (a.issues) or id = any (coalesce(a.fids, '{}'));
  end loop;
end $function$;

-- @verify
do $$ begin
  assert public.feedback_limit('00000000-0000-0000-0000-000000000000', 'questions_per_hour') = 10;
  assert public.feedback_limit('00000000-0000-0000-0000-000000000000', 'questions_per_day') = 30;
  assert pg_get_functiondef('public.agent_pump()'::regprocedure) like '%question lane%';
  assert pg_get_functiondef('public.feedback_retry()'::regprocedure) like '%a.fids%';
  assert pg_get_functiondef('public.feedback_slot(uuid, text)'::regprocedure) like '%questions_per_hour%';
  assert (public.feedback_pipeline() ->> 'q_cap')::int = 20;
  assert not public.agent_live(-1, 'no such key', 'reading');
  assert not public.agent_live(-1, 'no such key', 'something else');
  assert public.agent_question(-1, 'no such key') is null;
  assert public.agent_answer(-1, 'no such key', 'x') is null;
  assert exists (select 1 from cron.job where jobname = 'feedback-data-7-days');
  assert public.feedback_live() = '[]'::jsonb; -- nobody signed in
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000000', true);
  assert (public.feedback_my_limits() -> 'questions' ->> 'per_hour')::int = 10;
end $$;

-- @down
CREATE OR REPLACE FUNCTION public.feedback_retry()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare f record; m record; a record; ctx jsonb;
begin
  -- Reports and answers whose turn has come (they waited because of the limits): send them now.
  for f in select * from feedback
            where release_at <= now() and issue_number is null and dispatched_at is null and dispatch_tries = 0
              and release_at > now() - interval '2 days'
            order by release_at, id limit 20 loop
    ctx := (coalesce(f.context, '{}'::jsonb) - 'email') || jsonb_build_object('nickname', public.nickname_of(f.user_id),
             'urgent', f.urgent, 'screenshot', f.screenshot is not null, 'snapshot', f.snapshot is not null);
    update feedback set github_request_id = public.github_dispatch('feedback-issue.yml', jsonb_build_object(
             'feedback_id', f.id::text, 'kind', f.kind, 'message', left(f.message, 5000), 'context', left(ctx::text, 20000))),
           dispatched_at = now()
     where id = f.id;
  end loop;
  for m in select fm.id, fm.body, fm.feedback_id, fb.issue_number, fb.user_id, fb.message from feedback_messages fm join feedback fb on fb.id = fm.feedback_id
            where fm.author = 'user' and fm.release_at <= now() and fm.dispatched_at is null and fm.delivered_at is null
              and fm.dispatch_tries = 0 and fb.issue_number is not null and fm.release_at > now() - interval '2 days'
            order by fm.release_at, fm.id limit 20 loop
    update feedback set needs_agent = m.message !~* '^\s*(live-test|testmeldung)\M[^\n]*[0-9]{6}', status = 'new' where id = m.feedback_id;
    perform public.github_dispatch('feedback-reply.yml', jsonb_build_object(
      'issue', m.issue_number::text, 'nickname', public.nickname_of(m.user_id), 'message', m.body, 'message_id', m.id::text));
    update feedback_messages set dispatched_at = now() where id = m.id;
  end loop;
  -- Reports that didn't become an issue: send again, waiting 15 min × 2^tries since the last send.
  for f in select * from feedback
            where issue_number is null and coalesce(release_at, created_at) between now() - interval '2 days' and now() and dispatch_tries < 6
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
              and coalesce(fm.release_at, fm.created_at) between now() - interval '2 days' and now() and fm.dispatch_tries < 6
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
end $function$;

select cron.unschedule('feedback-data-7-days') where exists (select 1 from cron.job where jobname = 'feedback-data-7-days');
drop trigger if exists feedback_question_wake on public.feedback;
drop function if exists public.feedback_question_wake();
drop function if exists public.agent_push_targets_for(text, bigint);
drop function if exists public.agent_answer(bigint, text, text, boolean);
drop function if exists public.agent_question(bigint, text);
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
  if f.issue_number is not null then
    perform public.github_dispatch('feedback-reply.yml', jsonb_build_object(
      'issue', f.issue_number::text, 'nickname', public.nickname_of(f.user_id), 'message', new.body, 'message_id', new.id::text));
    if f.urgent then perform public.agent_pump(); end if;
  end if;
  return new;
end $function$;
drop trigger if exists feedback_live_clear on public.feedback_messages;
drop function if exists public.feedback_live_clear();
drop function if exists public.feedback_live();
drop function if exists public.agent_live(bigint, text, text);
CREATE OR REPLACE FUNCTION public.feedback_limit(uid uuid, what text)
 RETURNS integer
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select case what
           when 'reports_per_hour' then coalesce(l.reports_per_hour, 10)
           when 'reports_per_day'  then coalesce(l.reports_per_day, 30)
           when 'answers_per_day'  then coalesce(l.answers_per_day, 40)
           when 'uploads_per_day'  then coalesce(l.uploads_per_day, 10)
         end
    from (select 1) one left join feedback_limits l on l.user_id = uid
$function$;

CREATE OR REPLACE FUNCTION public.feedback_slot(uid uuid, what text)
 RETURNS timestamp with time zone
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  t timestamptz := now();
  mine timestamptz[];
  everyone timestamptz[] := '{}';
  n int; earliest timestamptz;
  per_hour int := public.feedback_limit(uid, 'reports_per_hour');
  per_day int := public.feedback_limit(uid, 'reports_per_day');
  answers int := public.feedback_limit(uid, 'answers_per_day');
  own boolean := exists (select 1 from feedback_limits where user_id = uid);
begin
  if what = 'report' then
    select coalesce(array_agg(x order by x), '{}') into mine from (
      select coalesce(release_at, created_at) x from feedback
       where user_id = uid and kind <> 'proposal' and not coalesce(context ? 'channel', false)
         and coalesce(release_at, created_at) > now() - interval '1 day') s;
    select coalesce(array_agg(x order by x), '{}') into everyone from (
      select coalesce(release_at, created_at) x from feedback
       where kind <> 'proposal' and not coalesce(context ? 'channel', false)
         and not exists (select 1 from feedback_limits l where l.user_id = feedback.user_id)
         and coalesce(release_at, created_at) > now() - interval '1 day') s;
  else
    select coalesce(array_agg(x order by x), '{}') into mine from (
      select coalesce(m.release_at, m.created_at) x from feedback_messages m join feedback f on f.id = m.feedback_id
       where f.user_id = uid and m.author = 'user' and coalesce(m.release_at, m.created_at) > now() - interval '1 day') s;
  end if;
  -- First come, first served: not before the last one still waiting.
  if coalesce(array_length(mine, 1), 0) > 0 and mine[array_length(mine, 1)] > t then t := mine[array_length(mine, 1)]; end if;
  loop
    if what = 'report' then
      select count(*), min(x) into n, earliest from unnest(mine) x where x > t - interval '1 hour' and x <= t;
      if n >= per_hour then t := earliest + interval '1 hour'; continue; end if;
      select count(*), min(x) into n, earliest from unnest(mine) x where x > t - interval '1 day' and x <= t;
      if n >= per_day then t := earliest + interval '1 day'; continue; end if;
      select count(*), min(x) into n, earliest from unnest(everyone) x where x > t - interval '1 day' and x <= t;
      if n >= 50 and not own then t := earliest + interval '1 day'; continue; end if;
    else
      select count(*), min(x) into n, earliest from unnest(mine) x where x > t - interval '1 day' and x <= t;
      if n >= answers then t := earliest + interval '1 day'; continue; end if;
    end if;
    exit;
  end loop;
  if t <= now() then return now(); end if;
  return date_bin('5 minutes', t + interval '299 seconds', timestamptz '2000-01-01 00:00+00');
end $function$;

CREATE OR REPLACE FUNCTION public.feedback_rate_limit()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare slot timestamptz;
begin
  if new.kind = 'proposal' or new.context ? 'channel' then return new; end if;
  if new.user_id is null then
    raise exception 'FEEDBACK_RATE_LIMIT';
  end if;
  -- Nothing is refused: over the limits a report waits for its turn (feedback_retry sends it then).
  slot := public.feedback_slot(new.user_id, 'report');
  if slot > now() then
    -- Against a runaway device: at most 30 waiting per person.
    if (select count(*) from feedback where user_id = new.user_id and release_at > now()) >= 30 then
      raise exception 'FEEDBACK_RATE_LIMIT';
    end if;
    new.release_at := slot;
  end if;
  return new;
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
    format('Danke, deine Nachricht ist gespeichert! Weil du gerade viele geschickt hast (sofort gehen höchstens %s pro Stunde und %s am Tag raus), kommt sie %s an die Reihe. Dann schauen wir sie uns an.',
           public.feedback_limit(new.user_id, 'reports_per_hour'), public.feedback_limit(new.user_id, 'reports_per_day'), public.feedback_when(new.release_at)),
    'ai', true);
  return new;
end $function$;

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
  -- Waiting for its turn (over the limits): feedback_retry sends it when the time comes.
  if new.release_at > now() then return new; end if;
  ctx := ctx || jsonb_build_object('nickname', public.nickname_of(new.user_id), 'urgent', new.urgent,
                                   'screenshot', new.screenshot is not null, 'snapshot', new.snapshot is not null);
  new.github_request_id := public.github_dispatch('feedback-issue.yml', jsonb_build_object(
    'feedback_id', new.id::text, 'kind', new.kind, 'message', left(new.message, 5000), 'context', left(ctx::text, 20000)));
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

CREATE OR REPLACE FUNCTION public.feedback_my_limits()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  uid uuid := auth.uid();
  own boolean;
begin
  if uid is null then return null; end if;
  own := exists (select 1 from feedback_limits where user_id = uid);
  return jsonb_build_object(
    'now', now(),
    'reports', jsonb_build_object(
      'per_hour', public.feedback_limit(uid, 'reports_per_hour'),
      'per_day', public.feedback_limit(uid, 'reports_per_day'),
      'last_hour', (select count(*) from feedback where user_id = uid and kind <> 'proposal' and not coalesce(context ? 'channel', false)
                      and coalesce(release_at, created_at) between now() - interval '1 hour' and now()),
      'last_day', (select count(*) from feedback where user_id = uid and kind <> 'proposal' and not coalesce(context ? 'channel', false)
                     and coalesce(release_at, created_at) between now() - interval '1 day' and now()),
      'waiting', (select count(*) from feedback where user_id = uid and release_at > now()),
      'next_turn', public.feedback_slot(uid, 'report')),
    'answers', jsonb_build_object(
      'per_day', public.feedback_limit(uid, 'answers_per_day'),
      'last_day', (select count(*) from feedback_messages m join feedback f on f.id = m.feedback_id
                     where f.user_id = uid and m.author = 'user' and coalesce(m.release_at, m.created_at) between now() - interval '1 day' and now()),
      'waiting', (select count(*) from feedback_messages m join feedback f on f.id = m.feedback_id
                    where f.user_id = uid and m.author = 'user' and m.release_at > now()),
      'next_turn', public.feedback_slot(uid, 'answer')),
    'shares', jsonb_build_object(
      'per_day', 10,
      'last_day', (select count(*) from feedback_shares s join feedback f on f.id = s.feedback_id
                     where f.user_id = uid and s.created_at > now() - interval '1 day')),
    'waiting_next', least(
      (select min(release_at) from feedback where user_id = uid and release_at > now()),
      (select min(m.release_at) from feedback_messages m join feedback f on f.id = m.feedback_id where f.user_id = uid and m.release_at > now())),
    'waiting_max', 30,
    -- Everyone's reports together (the person's own limits don't use it up: then null).
    'everyone', case when own then null else jsonb_build_object(
      'per_day', 50,
      'last_day', (select count(*) from feedback f where f.kind <> 'proposal' and not coalesce(f.context ? 'channel', false)
                     and not exists (select 1 from feedback_limits l where l.user_id = f.user_id)
                     and coalesce(f.release_at, f.created_at) between now() - interval '1 day' and now())) end);
end $function$;

alter table public.feedback_limits drop column if exists questions_per_day;
alter table public.feedback_limits drop column if exists questions_per_hour;
alter table public.agent_fires drop column if exists fids;
alter table public.agent_fires drop column if exists lane;
drop table if exists public.inbox_watch;
alter table public.feedback drop column if exists live_key;
alter table public.feedback drop column if exists live_at;
alter table public.feedback drop column if exists live;
alter table public.feedback drop constraint if exists feedback_data_size;
alter table public.feedback drop column if exists data;
