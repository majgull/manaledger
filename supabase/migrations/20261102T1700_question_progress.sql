-- The way to an answer, visible from the start (the owner: "when you send a question there is no
-- status shown for 1-2 minutes … show status related to the process before it hits Claude, and if
-- it doesn't work, like last time because of the network, state the error so the user can report
-- it or retry"). Before the assistant's own steps (agent_live: reading, data, …) the app now shows:
--   * the wake-up: sent to the routine, accepted (the session is starting, usually 1-2 minutes), or
--     refused (the routine's answer code, e.g. 429 when the Claude allowance is used up);
--   * an error the session reports: it couldn't reach the database (its network settings), or it
--     failed otherwise. A session that can't reach the database can't say so here itself: it writes
--     an internal status comment on the question's issue, and feedback-status.yml brings it here
--     (agent_live_error);
--   * "Nochmal versuchen" (try again): feedback_question_retry wakes the question again.
alter table public.feedback add column if not exists live_error jsonb;
alter table public.feedback add column if not exists live_error_at timestamptz;

-- For feedback-status.yml: what went wrong in a session, on the conversation of that issue.
create or replace function public.agent_live_error(secret text, issue int, what text, detail text) returns boolean
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if not public.agent_ok(secret) then raise exception 'forbidden'; end if;
  if what not in ('unreachable', 'failed') then raise exception 'what: unreachable or failed'; end if;
  update feedback set live_error = jsonb_build_object('what', what, 'detail', left(coalesce(detail, ''), 200)),
                      live_error_at = now()
   where issue_number = issue;
  get diagnostics n = row_count;
  return n > 0;
end $$;
revoke all on function public.agent_live_error(text, int, text, text) from public, authenticated;
grant execute on function public.agent_live_error(text, int, text, text) to anon;

-- "Nochmal versuchen" on a question whose wake-up went wrong (refused, an error, or no sign of the
-- assistant for 10 minutes): it waits for the question lane again (agent_pump wakes it at once, or
-- after the lane's 3 minutes). Not while it is waiting or the assistant is at work.
create or replace function public.feedback_question_retry(fid bigint) returns text
language plpgsql security definer set search_path = public as $$
declare f feedback; w record;
begin
  select * into f from feedback where id = fid and user_id = auth.uid();
  if not found or f.kind <> 'question' or f.status = 'done' then return 'no'; end if;
  if f.needs_agent then return 'waiting'; end if;
  select a.at, a.failed, r.status_code, r.timed_out, r.error_msg into w
    from agent_fires a left join net._http_response r on r.id = a.request
   where a.lane = 'questions' and f.id = any (a.fids) order by a.at desc limit 1;
  -- Busy: the newest wake-up went through (or is still on its way), no error since, and it or the
  -- assistant's last step is less than 10 minutes old.
  if w.at is not null
     and not (coalesce(w.failed, false) or coalesce(w.timed_out, false) or w.error_msg is not null
              or coalesce(w.status_code not between 200 and 299, false))
     and not coalesce(f.live_error_at > w.at, false)
     and (w.at > now() - interval '10 minutes' or f.live_at > now() - interval '10 minutes') then
    return 'busy';
  end if;
  update feedback set needs_agent = true, live_error = null, live_error_at = null where id = f.id;
  perform public.agent_pump();
  return 'again';
end $$;
revoke all on function public.feedback_question_retry(bigint) from public, anon;
grant execute on function public.feedback_question_retry(bigint) to authenticated;

CREATE OR REPLACE FUNCTION public.feedback_live()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if auth.uid() is not null then
    insert into inbox_watch (user_id, at) values (auth.uid(), now()) on conflict (user_id) do update set at = now();
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object(
           'id', f.id,
           'live', case when f.live_at > now() - interval '15 minutes' then f.live end,
           'live_at', f.live_at,
           'last_reply', (select max(m.created_at) from feedback_messages m where m.feedback_id = f.id and m.author = 'dev' and not m.auto),
           -- A question's newest wake-up: sent, answered by the routine (2xx: the session starts) or not.
           'wake', case when f.kind = 'question' then (
             select jsonb_build_object('at', a.at, 'failed', a.failed, 'answered', r.id is not null, 'code', r.status_code,
                                       'timed_out', coalesce(r.timed_out, false), 'error', r.error_msg is not null)
               from agent_fires a left join net._http_response r on r.id = a.request
              where a.lane = 'questions' and f.id = any (a.fids) order by a.at desc limit 1) end,
           'waiting', f.needs_agent,
           'error', f.live_error,
           'error_at', f.live_error_at)), '[]'::jsonb)
    from feedback f
   where f.user_id = auth.uid() and f.created_at > now() - interval '30 days');
end $function$;

-- @verify
do $$ begin
  assert exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'feedback' and column_name = 'live_error');
  assert (select prosrc from pg_proc where oid = 'public.feedback_live()'::regprocedure) like '%''wake''%';
  begin
    perform public.agent_live_error('wrong', 1, 'failed', 'x');
    assert false, 'agent_live_error without the secret';
  exception when others then
    if sqlerrm <> 'forbidden' then raise; end if;
  end;
  assert public.feedback_question_retry(-1) = 'no';
end $$;

-- @down
CREATE OR REPLACE FUNCTION public.feedback_live()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
end $function$;
drop function if exists public.feedback_question_retry(bigint);
drop function if exists public.agent_live_error(text, int, text, text);
alter table public.feedback drop column if exists live_error_at;
alter table public.feedback drop column if exists live_error;
