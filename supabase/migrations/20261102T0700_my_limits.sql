-- What the person's own limits are and how much of them is used, for "So funktioniert's" (how it
-- works) in Nachrichten (messages): reports, wishes and questions (an hour, a day), answers, shared
-- data, what is waiting for its turn and when the next one goes out, and the shared daily total.
-- Counted like feedback_slot() counts: the last hour and the last 24 hours, not calendar days.
create or replace function public.feedback_my_limits() returns jsonb
language plpgsql stable security definer set search_path = public as $$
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
end $$;
revoke all on function public.feedback_my_limits() from public, anon;
grant execute on function public.feedback_my_limits() to authenticated;

-- @verify
do $$ begin
  assert public.feedback_my_limits() is null; -- nobody signed in
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000000', true);
  assert (public.feedback_my_limits() -> 'reports' ->> 'per_hour')::int = 5;
  assert (public.feedback_my_limits() -> 'answers' ->> 'per_day')::int = 20;
  assert (public.feedback_my_limits() -> 'everyone' ->> 'per_day')::int = 50;
end $$;

-- @down
drop function if exists public.feedback_my_limits();
