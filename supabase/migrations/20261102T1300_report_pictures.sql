-- A report can carry more pictures than its first screenshot (wish #159: a draft that collects
-- screenshots on several pages, with 📷 in the draft bar): up to 4 more, in feedback.pictures (an
-- array of data: URLs, checked here). feedback-issue.yml puts them on the issue with the first one
-- (agent_report_pictures), for scripts/feedback-files.mjs.
alter table public.feedback add column if not exists pictures jsonb;

create or replace function public.feedback_report_pictures() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.pictures is null then return new; end if;
  if jsonb_typeof(new.pictures) <> 'array' or jsonb_array_length(new.pictures) > 4
     or exists (select 1 from jsonb_array_elements(new.pictures) e
                 where jsonb_typeof(e) <> 'string' or e #>> '{}' !~ '^data:image/(jpeg|png|webp);base64,' or length(e #>> '{}') > 900000) then
    raise exception 'FEEDBACK_BAD_PICTURE';
  end if;
  if jsonb_array_length(new.pictures) = 0 then new.pictures := null; end if;
  return new;
end $$;
revoke all on function public.feedback_report_pictures() from public, anon, authenticated;
drop trigger if exists feedback_report_pictures on public.feedback;
create trigger feedback_report_pictures before insert on public.feedback
  for each row execute function public.feedback_report_pictures();

-- For feedback-issue.yml: a report's further pictures.
create or replace function public.agent_report_pictures(secret text, fid bigint) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.agent_ok(secret) then raise exception 'forbidden'; end if;
  return (select f.pictures from feedback f where f.id = fid);
end $$;
revoke all on function public.agent_report_pictures(text, bigint) from public, authenticated;
grant execute on function public.agent_report_pictures(text, bigint) to anon;

-- @verify
do $$ begin
  assert exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'feedback' and column_name = 'pictures');
  assert exists (select 1 from pg_trigger where tgname = 'feedback_report_pictures');
  begin
    perform public.agent_report_pictures('wrong', 1);
    assert false, 'agent_report_pictures without the secret';
  exception when others then assert sqlerrm = 'forbidden', sqlerrm; end;
end $$;

-- @down
drop trigger if exists feedback_report_pictures on public.feedback;
drop function if exists public.feedback_report_pictures();
drop function if exists public.agent_report_pictures(text, bigint);
alter table public.feedback drop column if exists pictures;
