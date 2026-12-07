-- Keeps the database small and tells the health check how full it is.
-- Free plan: 500 MB. Rough sizes: one card row ≈ 1–2 KB, so about 100,000
-- cards across all friends use ~150 MB plus indexes and backup snapshots.

-- 1. (update-2026-10-21.sql replaces this function: it also records how far
--    the cleanup went, so long-offline devices re-download once.)
--    Deleted rows are kept 90 days (30 days of trash, plus time for every
--    device to hear about the deletion), then removed for good. Nightly.
create or replace function backup.purge_deleted() returns integer
language sql security definer set search_path = public as $$
  with gone as (
    delete from public.records
     where deleted and updated_at < (extract(epoch from now() - interval '90 days') * 1000)::bigint
    returning 1
  )
  select count(*)::integer from gone
$$;

select cron.unschedule('manaledger-purge-deleted') where exists (select 1 from cron.job where jobname = 'manaledger-purge-deleted');
select cron.schedule('manaledger-purge-deleted', '37 2 * * *', 'select backup.purge_deleted()');

-- 2. Size report for the daily health check (numbers only, no user data).
create or replace function public.storage_status() returns jsonb
language sql security definer set search_path = public as $$
  select jsonb_build_object(
    'db_mb', round(pg_database_size(current_database()) / 1048576.0),
    'limit_mb', 500,
    'rows', (select count(*) from public.records),
    'deleted_rows', (select count(*) from public.records where deleted)
  )
$$;
revoke all on function public.storage_status() from public;
grant execute on function public.storage_status() to anon, authenticated;
