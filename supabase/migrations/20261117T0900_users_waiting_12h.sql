-- The two-week evaluation (#199, decision #253) found the agent's own silence was the miss: it did not
-- run on 15 and 16 Nov 2026, users waited up to 1.9 days, and the 36-hour rule raised no alarm in
-- time. feedback_stuck() now also counts conversations where the user had the last word more than
-- 12 hours ago; the health check (twice a day) fails on them and tells the owner in his app.
-- users_waiting_36h stays for the weekly numbers.

CREATE OR REPLACE FUNCTION public.feedback_stuck()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  with waiting as (
    select coalesce((select max(m.created_at) from feedback_messages m where m.feedback_id = f.id), f.created_at) as since
      from feedback f
     where f.issue_number is not null and f.status <> 'done'
       and f.message !~* '^\s*(live-test|testmeldung)\M[^\n]*[0-9]{6}'
       and coalesce((select m.author from feedback_messages m where m.feedback_id = f.id order by m.created_at desc, m.id desc limit 1),
                    case when f.kind = 'proposal' then 'dev' else 'user' end) = 'user')
  select jsonb_build_object(
    'reports_without_issue', (select count(*) from feedback where issue_number is null
                                and created_at between now() - interval '7 days' and now() - interval '1 hour'),
    'replies_not_delivered', (select count(*) from feedback_messages fm join feedback f on f.id = fm.feedback_id
                                where fm.author = 'user' and fm.delivered_at is null and f.issue_number is not null
                                  and fm.created_at between now() - interval '7 days' and now() - interval '1 hour'),
    'failed_wakes_24h', (select count(*) from agent_fires where failed and at > now() - interval '1 day'),
    -- Open conversations where the last word is the user's and nobody answered: the agent isn't
    -- answering (Claude's limit, the scheduled task, its token), whatever the reason.
    'users_waiting_12h', (select count(*) from waiting where since < now() - interval '12 hours'),
    'users_waiting_36h', (select count(*) from waiting where since < now() - interval '36 hours'))
$function$;

-- @verify
do $$ begin
  assert (public.feedback_stuck() ? 'users_waiting_12h');
  assert (public.feedback_stuck() ? 'users_waiting_36h');
  assert ((public.feedback_stuck()->>'users_waiting_12h')::int >= (public.feedback_stuck()->>'users_waiting_36h')::int);
end $$;

-- @down
CREATE OR REPLACE FUNCTION public.feedback_stuck()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select jsonb_build_object(
    'reports_without_issue', (select count(*) from feedback where issue_number is null
                                and created_at between now() - interval '7 days' and now() - interval '1 hour'),
    'replies_not_delivered', (select count(*) from feedback_messages fm join feedback f on f.id = fm.feedback_id
                                where fm.author = 'user' and fm.delivered_at is null and f.issue_number is not null
                                  and fm.created_at between now() - interval '7 days' and now() - interval '1 hour'),
    'failed_wakes_24h', (select count(*) from agent_fires where failed and at > now() - interval '1 day'),
    -- Open conversations where the last word is the user's and nobody answered for 36 hours: the agent
    -- isn't answering (Claude's limit, the scheduled task, its token), whatever the reason.
    'users_waiting_36h', (select count(*) from feedback f
       where f.issue_number is not null and f.status <> 'done'
         and f.message !~* '^\s*(live-test|testmeldung)\M[^\n]*[0-9]{6}'
         and coalesce((select m.author from feedback_messages m where m.feedback_id = f.id order by m.created_at desc, m.id desc limit 1),
                      case when f.kind = 'proposal' then 'dev' else 'user' end) = 'user'
         and coalesce((select max(m.created_at) from feedback_messages m where m.feedback_id = f.id), f.created_at) < now() - interval '36 hours'))
$function$;

