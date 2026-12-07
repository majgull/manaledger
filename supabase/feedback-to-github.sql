-- Sends every new feedback report to GitHub, where the workflow
-- .github/workflows-reference/feedback-issue.yml turns it into an issue.
--
-- One-time setup (the README explains where to get the token):
--   1. Run this whole file in the SQL editor.
--   2. Store the GitHub token:
--        select vault.create_secret('github_pat_…', 'github_feedback_token');
--      (to replace it later: select vault.update_secret(id, 'new token')
--       from vault.secrets where name = 'github_feedback_token';)

create extension if not exists pg_net with schema extensions;

-- Screenshots go to a public bucket under random names, so the issue can show them.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('feedback', 'feedback', true, 2097152, array['image/jpeg', 'image/png'])
on conflict (id) do nothing;

-- Uploads: signed-in users only, with a daily limit (hardening.sql / update-2026-10-21.sql).
drop policy if exists "anyone can upload feedback screenshots" on storage.objects;

alter table public.feedback add column if not exists github_request_id bigint;

create or replace function public.feedback_to_github() returns trigger
language plpgsql security definer set search_path = public, extensions as $$
declare
  token text;
  ctx jsonb;
begin
  select decrypted_secret into token from vault.decrypted_secrets where name = 'github_feedback_token';
  if token is null then
    return new; -- not set up yet: the report is still saved
  end if;
  -- Add the sender's e-mail so you know which friend wrote it.
  ctx := coalesce(new.context, '{}'::jsonb)
         || jsonb_build_object('email', (select email from auth.users where id = new.user_id));
  new.github_request_id := net.http_post(
    url := 'https://api.github.com/repos/majgull/manaledger/actions/workflows/feedback-issue.yml/dispatches',
    headers := jsonb_build_object(
      'Authorization', 'Bearer ' || token,
      'Accept', 'application/vnd.github+json',
      'X-GitHub-Api-Version', '2022-11-28',
      'User-Agent', 'manaledger-feedback'),
    body := jsonb_build_object(
      'ref', 'main',
      'inputs', jsonb_build_object(
        'feedback_id', new.id::text,
        'kind', new.kind,
        'message', left(new.message, 5000),
        'screenshot', case when new.screenshot like 'https://%' then new.screenshot else '' end,
        'context', left(ctx::text, 20000)))
  );
  return new;
end $$;

drop trigger if exists feedback_to_github on public.feedback;
create trigger feedback_to_github before insert on public.feedback
  for each row execute function public.feedback_to_github();
