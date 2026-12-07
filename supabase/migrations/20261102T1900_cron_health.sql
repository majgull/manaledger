-- The database's own scheduled jobs (pg_cron: agent_pump, feedback_retry, the prices, the backup …)
-- had no one watching them: when one keeps failing, its work silently stops (question 65 was never
-- woken again although feedback_retry should have, and nothing said why). cron_health() tells the
-- daily health check (maintenance.yml) and the weekly report how each job ran in the last 24 hours:
-- runs, failures, and the last error, cut short and with anything like an e-mail address removed
-- (it is printed in a GitHub issue). Public like storage_status() and feedback_stuck(): it shows
-- job names and error texts, no data.
create or replace function public.cron_health() returns jsonb
language sql stable security definer set search_path = public, cron as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'job', j.jobname,
           'schedule', j.schedule,
           'runs_24h', (select count(*) from cron.job_run_details d where d.jobid = j.jobid and d.start_time > now() - interval '1 day'),
           'failed_24h', (select count(*) from cron.job_run_details d where d.jobid = j.jobid and d.start_time > now() - interval '1 day' and d.status = 'failed'),
           'last_run', (select max(d.start_time) from cron.job_run_details d where d.jobid = j.jobid),
           'last_error', (select left(regexp_replace(d.return_message, '[^\s@()<>,;:"'']+@[^\s@()<>,;:"'']+', '…', 'g'), 300)
                            from cron.job_run_details d
                           where d.jobid = j.jobid and d.status = 'failed' and d.start_time > now() - interval '1 day'
                           order by d.start_time desc limit 1))
           order by j.jobname), '[]'::jsonb)
    from cron.job j
$$;
revoke all on function public.cron_health() from public;
grant execute on function public.cron_health() to anon, authenticated;

-- @verify
do $$ begin
  assert jsonb_typeof(public.cron_health()) = 'array';
end $$;

-- @down
drop function if exists public.cron_health();
