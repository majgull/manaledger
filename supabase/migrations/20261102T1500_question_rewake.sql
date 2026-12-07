-- A question whose wake-up led to nothing gets another one. The question lane wakes the assistant
-- once per question (agent_pump clears needs_agent); when that session fails without answering (it
-- couldn't reach the database because of its network settings, it got stuck, it ran out of time),
-- the question used to wait for good: the person who asked saw no answer and nothing put it back in
-- line. Now feedback_retry (every few minutes) puts it back after 30 minutes without an answer and
-- without a sign of work, at most 3 wake-ups per question in 6 hours. Answers through the
-- question's issue (the assistant's fallback when the database can't be reached, delivered by
-- feedback-sync.yml) count as answers too: they arrive as the assistant's messages.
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
  -- Question-lane wake-ups that led to nothing (the session failed, e.g. it couldn't reach the
  -- database or got stuck): after 30 minutes without an answer, and no sign of work for 15 minutes,
  -- the question waits again. At most 3 wake-ups per question in 6 hours, so a question that keeps
  -- failing doesn't use up the lane's rounds; after that it's for the daily health check.
  -- (q, qm: f and m are this function's loop variables)
  update feedback q set needs_agent = true
   where q.kind = 'question' and not q.needs_agent and q.status <> 'done'
     and (q.live_at is null or q.live_at < now() - interval '15 minutes')
     and (select max(af.at) from agent_fires af where af.lane = 'questions' and q.id = any (af.fids) and not af.failed)
         between now() - interval '6 hours' and now() - interval '30 minutes'
     and not exists (select 1 from feedback_messages qm
                      where qm.feedback_id = q.id and qm.author = 'dev' and not qm.auto
                        and qm.created_at > (select max(af.at) from agent_fires af where af.lane = 'questions' and q.id = any (af.fids)))
     and (select count(*) from agent_fires af where af.lane = 'questions' and q.id = any (af.fids) and af.at > now() - interval '6 hours') < 3;
end $function$;

-- @verify
do $$ begin
  assert (select prosrc from pg_proc where oid = 'public.feedback_retry()'::regprocedure) like '%Question-lane wake-ups that led to nothing%';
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
