-- Who wrote a reply: the AI assistant (Claude) or a human (the developer). The app shows it on
-- every reply, so it is always clear who answered. feedback-sync.yml tells them apart: comments
-- from the assistant carry the Claude Code footer or start with <!-- ki -->.
alter table public.feedback_messages add column if not exists source text check (source in ('ai', 'human'));

drop function if exists public.agent_reply(text, int, bigint, text);
create or replace function public.agent_reply(secret text, issue int, comment_id bigint, body text, who text default null)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.agent_ok(secret) then raise exception 'forbidden'; end if;
  insert into feedback_messages (feedback_id, author, body, github_comment_id, source)
  select f.id, 'dev', left(agent_reply.body, 5000), comment_id, case when who in ('ai', 'human') then who end
    from feedback f where f.issue_number = issue
  on conflict (github_comment_id) do update set body = excluded.body, source = coalesce(excluded.source, feedback_messages.source);
end $$;
revoke all on function public.agent_reply(text, int, bigint, text, text) from public, authenticated;
grant execute on function public.agent_reply(text, int, bigint, text, text) to anon;

-- @verify
do $$ begin
  assert to_regprocedure('public.agent_reply(text,int,bigint,text,text)') is not null;
  assert exists (select 1 from information_schema.columns where table_name = 'feedback_messages' and column_name = 'source');
end $$;

-- @down
drop function if exists public.agent_reply(text, int, bigint, text, text);
create or replace function public.agent_reply(secret text, issue int, comment_id bigint, body text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.agent_ok(secret) then raise exception 'forbidden'; end if;
  insert into feedback_messages (feedback_id, author, body, github_comment_id)
  select f.id, 'dev', left(agent_reply.body, 5000), comment_id from feedback f where f.issue_number = issue
  on conflict (github_comment_id) do update set body = excluded.body;
end $$;
revoke all on function public.agent_reply(text, int, bigint, text) from public, authenticated;
grant execute on function public.agent_reply(text, int, bigint, text) to anon;
alter table public.feedback_messages drop column if exists source;
