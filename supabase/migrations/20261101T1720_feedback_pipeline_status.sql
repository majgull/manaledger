-- What the feedback inbox shows about the automation: how many quick runs of the assistant are
-- left (6 per 24 hours, 15 minutes apart: the same numbers as public.agent_pump()), when the next
-- one can happen, and for each of the caller's own messages whether it is waiting and when the
-- assistant last looked at it. No one else's messages, no content.
create or replace function public.feedback_pipeline() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'now', now(),
    'cap', 6,
    'cooldown_min', 15,
    'fires_24h', (select count(*) from agent_fires where at > now() - interval '1 day'),
    'oldest_24h', (select min(at) from agent_fires where at > now() - interval '1 day'),
    'last_fire', (select max(at) from agent_fires),
    'quick_runs', exists (select 1 from vault.secrets where name = 'routine_fire_token'),
    'mine', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', f.id,
        'issue', f.issue_number,
        'waiting', f.needs_agent,
        'last_look', (select max(a.at) from agent_fires a where f.issue_number = any (a.issues))))
      from feedback f where f.user_id = auth.uid()), '[]'::jsonb))
$$;
revoke all on function public.feedback_pipeline() from public, anon;
grant execute on function public.feedback_pipeline() to authenticated;

-- @verify
do $$ begin
  assert to_regprocedure('public.feedback_pipeline()') is not null;
end $$;

-- @down
drop function if exists public.feedback_pipeline();
