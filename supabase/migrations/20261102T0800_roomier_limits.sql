-- The usual limits, roomier: 10 reports, wishes or questions an hour (was 5) and 30 a day (was 10),
-- 40 answers a day (was 20). These are
-- only reached in an unusual burst; over them a message waits for its turn, nothing is refused. What
-- costs (the assistant's wake-ups: 10 a day for everyone together, batched) has its own cap, which
-- doesn't change; the shared 50 a day for everyone stays too.
create or replace function public.feedback_limit(uid uuid, what text) returns int
language sql stable security definer set search_path = public as $$
  select case what
           when 'reports_per_hour' then coalesce(l.reports_per_hour, 10)
           when 'reports_per_day'  then coalesce(l.reports_per_day, 30)
           when 'answers_per_day'  then coalesce(l.answers_per_day, 40)
           when 'uploads_per_day'  then coalesce(l.uploads_per_day, 10)
         end
    from (select 1) one left join feedback_limits l on l.user_id = uid
$$;

-- @verify
do $$ begin
  assert public.feedback_limit('00000000-0000-0000-0000-000000000000', 'reports_per_hour') = 10;
  assert public.feedback_limit('00000000-0000-0000-0000-000000000000', 'reports_per_day') = 30;
  assert public.feedback_limit('00000000-0000-0000-0000-000000000000', 'answers_per_day') = 40;
  -- Someone with their own limits keeps them (the owner's account: 20 an hour).
  assert not exists (select 1 from public.feedback_limits l
                      where l.reports_per_hour is not null and public.feedback_limit(l.user_id, 'reports_per_hour') <> l.reports_per_hour);
end $$;

-- @down
create or replace function public.feedback_limit(uid uuid, what text) returns int
language sql stable security definer set search_path = public as $$
  select case what
           when 'reports_per_hour' then coalesce(l.reports_per_hour, 5)
           when 'reports_per_day'  then coalesce(l.reports_per_day, 10)
           when 'answers_per_day'  then coalesce(l.answers_per_day, 20)
           when 'uploads_per_day'  then coalesce(l.uploads_per_day, 10)
         end
    from (select 1) one left join feedback_limits l on l.user_id = uid
$$;
