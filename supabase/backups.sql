-- Automatic backups, nightly at 02:13 UTC:
--  1. a snapshot inside the database (kept 3 days) against sync bugs;
--  2. an off-site copy: the database hands the GitHub workflow
--     .github/workflows-reference/backup.yml a one-time key (valid 30 minutes); the
--     workflow fetches the backup with it and stores it gzipped on the
--     "backups" branch of the private repo (kept 30 days).
-- No long-lived password is stored in GitHub. Restore: see README.

create extension if not exists pg_cron;
create schema if not exists backup; -- not exposed through the app's API

create table if not exists backup.snapshots (
  id       bigint generated always as identity primary key,
  taken_at timestamptz not null default now(),
  data     jsonb not null
);

create table if not exists backup.tokens (
  hash       text primary key,
  expires_at timestamptz not null
);

-- Everything needed to rebuild the collections: cards and folders, which
-- account they belong to (with e-mail, to re-link after a rebuild), invites.
-- with_prices: the price history too (only for the off-site copy; it can't
-- be downloaded again, while the in-database snapshots stay small).
drop function if exists backup.collect();
-- plpgsql (not sql) so this file also installs before prices.sql exists.
create or replace function backup.collect(with_prices boolean default false) returns jsonb
language plpgsql security definer set search_path = public, backup as $$
begin
  return jsonb_build_object(
    'taken_at', now(),
    'records', (select coalesce(jsonb_agg(to_jsonb(r) order by r.user_id, r.id), '[]'::jsonb) from public.records r),
    'users', (select coalesce(jsonb_agg(jsonb_build_object('id', u.id, 'email', u.email, 'created_at', u.created_at)), '[]'::jsonb) from auth.users u),
    'invites', (select coalesce(jsonb_agg(to_jsonb(i)), '[]'::jsonb) from public.invites i)
  ) || case when with_prices and to_regclass('prices.series') is not null then jsonb_build_object(
    'price_series', (select coalesce(jsonb_agg(to_jsonb(s)), '[]'::jsonb) from prices.series s),
    'portfolio', (select coalesce(jsonb_agg(to_jsonb(p)), '[]'::jsonb) from prices.portfolio p)
  ) else '{}'::jsonb end;
end $$;

create or replace function backup.nightly() returns void
language plpgsql security definer set search_path = public, backup, extensions as $$
declare
  token text := encode(gen_random_bytes(32), 'hex');
  gh text;
begin
  insert into backup.snapshots (data) values (backup.collect());
  delete from backup.snapshots where taken_at < now() - interval '3 days';
  delete from backup.tokens where expires_at < now();

  select decrypted_secret into gh from vault.decrypted_secrets where name = 'github_feedback_token';
  if gh is null then return; end if;
  insert into backup.tokens (hash, expires_at) values (encode(digest(token, 'sha256'), 'hex'), now() + interval '30 minutes');
  perform net.http_post(
    url := 'https://api.github.com/repos/majgull/manaledger/actions/workflows/backup.yml/dispatches',
    headers := jsonb_build_object(
      'Authorization', 'Bearer ' || gh,
      'Accept', 'application/vnd.github+json',
      'X-GitHub-Api-Version', '2022-11-28',
      'User-Agent', 'manaledger-backup'),
    body := jsonb_build_object('ref', 'main', 'inputs', jsonb_build_object('token', token))
  );
end $$;

-- Called by the GitHub workflow with its one-time key.
create or replace function public.export_backup(token text) returns jsonb
language plpgsql security definer set search_path = public, backup, extensions as $$
begin
  delete from backup.tokens
   where hash = encode(digest(token, 'sha256'), 'hex') and expires_at > now();
  if not found then
    raise exception 'invalid or expired backup token';
  end if;
  return backup.collect(true);
end $$;
revoke all on function public.export_backup(text) from public;
grant execute on function public.export_backup(text) to anon;

select cron.unschedule('manaledger-nightly-backup') where exists (select 1 from cron.job where jobname = 'manaledger-nightly-backup');
select cron.schedule('manaledger-nightly-backup', '13 2 * * *', 'select backup.nightly()');
