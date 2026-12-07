-- Replies can carry a clickable sketch ([[sketch:name.html]], scripts/storyboard.mjs): one
-- self-contained HTML file, kept like a reply's pictures (feedback_messages.images, as a data: URL)
-- and shown by the app in a sandboxed frame. Same size limit as a picture.
create or replace function public.agent_reply_image(secret text, comment_id bigint, name text, data text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.agent_ok(secret) then raise exception 'forbidden'; end if;
  if length(data) > 900000 or name !~ '^[a-z0-9._-]{1,60}$'
     or not (data ~ '^data:image/(jpeg|png|webp);base64,' or (name ~ '\.html$' and data ~ '^data:text/html;base64,')) then
    raise exception 'bad picture';
  end if;
  update feedback_messages set images = coalesce(images, '{}'::jsonb) || jsonb_build_object(name, data)
   where github_comment_id = comment_id;
end $$;

-- @verify
do $$ begin
  assert pg_get_functiondef('public.agent_reply_image(text, bigint, text, text)'::regprocedure) like '%text/html%';
end $$;

-- @down
create or replace function public.agent_reply_image(secret text, comment_id bigint, name text, data text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.agent_ok(secret) then raise exception 'forbidden'; end if;
  if data !~ '^data:image/(jpeg|png|webp);base64,' or length(data) > 900000 or name !~ '^[a-z0-9._-]{1,60}$' then
    raise exception 'bad picture';
  end if;
  update feedback_messages set images = coalesce(images, '{}'::jsonb) || jsonb_build_object(name, data)
   where github_comment_id = comment_id;
end $$;
