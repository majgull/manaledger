-- A person can add up to 3 pictures to an answer in a conversation (a screenshot from their phone,
-- with their own marks on it): kept on the row like a reply's pictures (feedback_messages.images),
-- shown in the conversation, posted to the issue for the agent (feedback-reply.yml, through
-- agent_answer_pictures) and given to the question lane (agent_question).
create or replace function public.feedback_answer_pictures() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.author <> 'user' or new.images is null then return new; end if;
  if jsonb_typeof(new.images) <> 'object' or (select count(*) from jsonb_each(new.images)) > 3
     or exists (select 1 from jsonb_each(new.images) e
                 where e.key !~ '^mine-[1-3]\.(jpg|png|webp)$' or jsonb_typeof(e.value) <> 'string'
                    or e.value #>> '{}' !~ '^data:image/(jpeg|png|webp);base64,' or length(e.value #>> '{}') > 900000) then
    raise exception 'FEEDBACK_BAD_PICTURE';
  end if;
  return new;
end $$;
revoke all on function public.feedback_answer_pictures() from public, anon, authenticated;
drop trigger if exists feedback_answer_pictures on public.feedback_messages;
create trigger feedback_answer_pictures before insert on public.feedback_messages
  for each row execute function public.feedback_answer_pictures();

-- For feedback-reply.yml: the pictures of one answer, to put on the issue.
create or replace function public.agent_answer_pictures(secret text, message_id bigint) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.agent_ok(secret) then raise exception 'forbidden'; end if;
  return (select m.images from feedback_messages m where m.id = message_id and m.author = 'user');
end $$;
revoke all on function public.agent_answer_pictures(text, bigint) from public, authenticated;
grant execute on function public.agent_answer_pictures(text, bigint) to anon;

-- The question lane sees an answer's pictures too.
CREATE OR REPLACE FUNCTION public.agent_question(question bigint, key text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select jsonb_build_object(
    'id', f.id, 'issue', f.issue_number, 'kind', f.kind, 'asked', f.created_at, 'status', f.status,
    'nickname', public.nickname_of(f.user_id), 'message', f.message, 'from', f.context ->> 'from',
    'page', f.snapshot, 'data', f.data, 'screenshot', f.screenshot is not null,
    'conversation', coalesce((select jsonb_agg(jsonb_build_object('id', m.id, 'at', m.created_at, 'author', m.author, 'body', m.body, 'pictures', case when m.author = 'user' then m.images end) order by m.created_at, m.id)
                                from feedback_messages m where m.feedback_id = f.id and not m.auto), '[]'::jsonb))
    from feedback f where f.id = question and f.live_key = key
$function$;

-- @verify
do $$ begin
  assert exists (select 1 from pg_trigger where tgname = 'feedback_answer_pictures');
  assert pg_get_functiondef('public.agent_question(bigint, text)'::regprocedure) like '%pictures%';
  begin
    perform public.agent_answer_pictures('wrong', 1);
    assert false, 'agent_answer_pictures without the secret';
  exception when others then assert sqlerrm = 'forbidden', sqlerrm; end;
end $$;

-- @down
drop trigger if exists feedback_answer_pictures on public.feedback_messages;
drop function if exists public.feedback_answer_pictures();
drop function if exists public.agent_answer_pictures(text, bigint);
CREATE OR REPLACE FUNCTION public.agent_question(question bigint, key text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select jsonb_build_object(
    'id', f.id, 'issue', f.issue_number, 'kind', f.kind, 'asked', f.created_at, 'status', f.status,
    'nickname', public.nickname_of(f.user_id), 'message', f.message, 'from', f.context ->> 'from',
    'page', f.snapshot, 'data', f.data, 'screenshot', f.screenshot is not null,
    'conversation', coalesce((select jsonb_agg(jsonb_build_object('at', m.created_at, 'author', m.author, 'body', m.body) order by m.created_at, m.id)
                                from feedback_messages m where m.feedback_id = f.id and not m.auto), '[]'::jsonb))
    from feedback f where f.id = question and f.live_key = key
$function$;
