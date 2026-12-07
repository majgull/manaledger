-- The owner in the app (asked for on 2 Nov): what needs his decision, and the weekly report, arrive
-- in his Nachrichten as conversations of their own (kind "owner", "👑 Für dich"); and what he writes
-- from his account is his decision (issues labelled "owner", answers marked "the owner").
-- His account: the one with the owner's limits (feedback_limits.why = 'owner', migration 20261102T0600).
create or replace function public.is_owner(uid uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from feedback_limits where user_id = uid and why = 'owner')
$$;
revoke all on function public.is_owner(uuid) from public, anon, authenticated;

alter table public.feedback drop constraint if exists feedback_kind_check;
alter table public.feedback add constraint feedback_kind_check check (kind in ('bug', 'wish', 'question', 'proposal', 'owner')) not valid;

-- Only agent_owner_note makes them; nobody can send one from the app.
create or replace function public.feedback_owner_kind() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.kind = 'owner' and auth.uid() is not null then raise exception 'FEEDBACK_KIND'; end if;
  return new;
end $$;
revoke all on function public.feedback_owner_kind() from public, anon, authenticated;
drop trigger if exists feedback_owner_kind on public.feedback;
create trigger feedback_owner_kind before insert on public.feedback for each row execute function public.feedback_owner_kind();

-- For feedback-propose.yml: an issue labelled "owner" becomes a conversation in the owner's inbox.
-- what: 'decision' (something only he can decide) or 'report' (the weekly report). Like proposals,
-- outside every limit and the pipeline counts (context "channel").
create or replace function public.agent_owner_note(secret text, issue int, title text, body text, what text default 'decision')
returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid; fid bigint;
begin
  if not public.agent_ok(secret) then raise exception 'forbidden'; end if;
  perform pg_advisory_xact_lock(hashtext('agent_owner_note'), issue);
  select id into fid from feedback where issue_number = issue;
  if fid is not null then return jsonb_build_object('id', fid, 'created', false); end if;
  select user_id into uid from feedback_limits where why = 'owner' limit 1;
  if uid is null then raise exception 'no owner account'; end if;
  insert into feedback (user_id, kind, message, issue_number, needs_agent, context, seen_at)
  values (uid, 'owner', left(title, 5000), issue, false,
          jsonb_build_object('channel', 'owner', 'what', case when what = 'report' then 'report' else 'decision' end, 'source', issue),
          now() - interval '1 second')
  returning id into fid;
  if length(btrim(coalesce(body, ''))) > 0 then
    insert into feedback_messages (feedback_id, author, body, source) values (fid, 'dev', left(body, 5000), 'ai');
  end if;
  return jsonb_build_object('id', fid, 'created', true);
end $$;
revoke all on function public.agent_owner_note(text, int, text, text, text) from public, authenticated;
grant execute on function public.agent_owner_note(text, int, text, text, text) to anon;

-- For feedback-issue.yml and feedback-reply.yml: is this report, or this answer, from the owner?
create or replace function public.agent_is_owner(secret text, fid bigint default null, message_id bigint default null) returns boolean
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.agent_ok(secret) then raise exception 'forbidden'; end if;
  return public.is_owner((select f.user_id from feedback f
                           where f.id = coalesce(fid, (select m.feedback_id from feedback_messages m where m.id = message_id and m.author = 'user'))));
end $$;
revoke all on function public.agent_is_owner(text, bigint, bigint) from public, authenticated;
grant execute on function public.agent_is_owner(text, bigint, bigint) to anon;

-- @verify
do $$ begin
  assert exists (select 1 from pg_constraint where conname = 'feedback_kind_check' and pg_get_constraintdef(oid) like '%owner%');
  assert exists (select 1 from pg_trigger where tgname = 'feedback_owner_kind');
  assert public.is_owner('00000000-0000-0000-0000-000000000000') = false;
  begin
    perform public.agent_owner_note('wrong', 1, 'x', 'y');
    assert false, 'agent_owner_note without the secret';
  exception when others then assert sqlerrm = 'forbidden', sqlerrm; end;
  begin
    perform public.agent_is_owner('wrong', 1);
    assert false, 'agent_is_owner without the secret';
  exception when others then assert sqlerrm = 'forbidden', sqlerrm; end;
end $$;

-- @down
drop function if exists public.agent_is_owner(text, bigint, bigint);
drop function if exists public.agent_owner_note(text, int, text, text, text);
drop trigger if exists feedback_owner_kind on public.feedback;
drop function if exists public.feedback_owner_kind();
alter table public.feedback drop constraint if exists feedback_kind_check;
alter table public.feedback add constraint feedback_kind_check check (kind in ('bug', 'wish', 'question', 'proposal')) not valid;
drop function if exists public.is_owner(uuid);
