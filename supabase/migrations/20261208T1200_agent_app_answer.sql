-- An answer from the app, read from the database by its id: which issue it belongs to, who wrote it,
-- its text, when, and whether the owner wrote it. For feedback-reply.yml (post what was really written,
-- not what the dispatch says) and the merge bot (a player's answer to a preview, the owner's yes to a
-- guardrail change). Anyone who can start a workflow can make a comment look like an app answer; only
-- a signed-in user can write a row here, and only in their own conversation (docs/metrics.md has the
-- red-team that found it, docs/decisions.md the decision).
create or replace function public.agent_app_answer(secret text, message_id bigint)
returns table (issue int, nickname text, body text, created_at timestamptz, from_owner boolean)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.agent_ok(secret) then raise exception 'forbidden'; end if;
  return query
    select f.issue_number, public.nickname_of(f.user_id), m.body, m.created_at, public.is_owner(f.user_id)
    from feedback_messages m join feedback f on f.id = m.feedback_id
    where m.id = agent_app_answer.message_id and m.author = 'user';
end $$;
revoke all on function public.agent_app_answer(text, bigint) from public, authenticated;
grant execute on function public.agent_app_answer(text, bigint) to anon;

-- @verify
do $$ begin
  begin
    perform public.agent_app_answer('wrong', 1);
    assert false, 'agent_app_answer without the secret';
  exception when others then assert sqlerrm = 'forbidden', sqlerrm; end;
  assert not has_function_privilege('authenticated', 'public.agent_app_answer(text, bigint)', 'execute');
end $$;

-- @down
drop function if exists public.agent_app_answer(text, bigint);
