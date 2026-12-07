-- The site is public (anyone can use it on their own device), so anything that
-- writes to the server needs an account, and accounts need an invite.

-- Feedback: only signed-in users, as themselves, at most 5 per hour each.
drop policy if exists "anyone can send feedback" on public.feedback;
drop policy if exists "signed-in users send feedback" on public.feedback;
create policy "signed-in users send feedback" on public.feedback
  for insert to authenticated with check (user_id = auth.uid());

create or replace function public.feedback_rate_limit() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if (select count(*) from feedback where user_id = new.user_id and created_at > now() - interval '1 hour') >= 5 then
    raise exception 'FEEDBACK_RATE_LIMIT';
  end if;
  return new;
end $$;
-- Named so it runs before feedback_to_github (triggers fire in name order).
drop trigger if exists feedback_rate_limit on public.feedback;
create trigger feedback_rate_limit before insert on public.feedback
  for each row execute function public.feedback_rate_limit();

-- Screenshot uploads: only signed-in users.
drop policy if exists "anyone can upload feedback screenshots" on storage.objects;
drop policy if exists "signed-in users upload feedback screenshots" on storage.objects;
create policy "signed-in users upload feedback screenshots" on storage.objects
  for insert to authenticated with check (bucket_id = 'feedback');
