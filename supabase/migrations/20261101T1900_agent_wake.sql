-- The merge bot (.github/scripts/automerge.cjs) wakes the feedback agent when a pull request for a
-- feedback issue has a conflict or red tests, and the deploy check does when a change broke the
-- live app. Same rules as for new messages (agent_pump: 10 rounds a day, 15 minutes apart).
create or replace function public.agent_wake(secret text, issue int)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.agent_ok(secret) then raise exception 'forbidden'; end if;
  update feedback set needs_agent = true where issue_number = issue;
  perform public.agent_pump();
end $$;
revoke all on function public.agent_wake(text, int) from public, authenticated;
grant execute on function public.agent_wake(text, int) to anon;

-- @verify
do $$ begin
  assert to_regprocedure('public.agent_wake(text,int)') is not null;
end $$;

-- @down
drop function if exists public.agent_wake(text, int);
