# Database changes

Every change to the database is a file here. `.github/workflows/migrate.yml` applies it
automatically and checks it (`scripts/migrate.mjs` does the work). The older `supabase/*.sql`
files were applied by hand before this existed; they stay as the record of how things were built.

## A migration file

Name: `YYYYMMDDTHHMM_what.sql` (applied in name order, each once).

```sql
-- @expect-row-loss: feedback        (optional: tables that may lose rows on purpose)
-- @drops: old_function, old_table    (optional: things it removes on purpose)
<the change>

-- @verify
<statements that fail if the change didn't work, e.g. do $$ begin assert …; end $$;>

-- @down
<how to undo it>
```

## Trying a change locally

`scripts/local-db.sh` starts a throwaway Postgres 16 (port 55432) with stand-ins for Supabase's own
parts (`supabase/dev/stubs.sql`: auth, vault, pg_net, pg_cron, storage), the setup files and every
migration, applied and checked like in production. Then apply yours with
`SUPABASE_DB_URL=$(scripts/local-db.sh url) node scripts/migrate.mjs apply`, call its functions with
`psql`, and try `migrate.mjs down <version>`. pg_net only records requests (`net.http_request_queue`);
put answers into `net._http_response` yourself. `scripts/local-db.sh stop` removes it.

## What happens

1. **On a branch** (e.g. for a preview), against the production database before any review: only
   new things run (new tables and columns, new functions, policies, triggers and grants on new
   tables, indexes). Everything else waits until the branch is merged: anything that changes or
   removes existing data ("contract": drop table or column, delete, update, truncate, type changes,
   renames), and anything that changes what exists (a new body for an existing function or view,
   drops of functions, policies or triggers, access rules, grants or triggers on existing tables,
   rows added to existing tables, scheduled jobs, secrets, extensions, do-blocks, function calls).
   The rules are in `scripts/migrate-parse.mjs`, tested by `scripts/migrate-parse.test.mjs`.
2. **Before anything runs:** a full dump of the app's schemas (with `pg_dump` of the server's own major
   version), attached to the run for 14 days.
3. **Each migration runs in one transaction** together with its `@verify` checks. Any error, and
   nothing at all has changed.
4. **Contract changes** first copy every table they touch to `ops.<table>__<version>` (kept
   14 days), in the same transaction. A `@down` section is required for them.
5. **After commit, a health check** compares with before: no table gone, no unannounced loss of
   rows (more than 1 %), row level security still on everywhere it was (and on new tables), no
   access rules or functions lost, the app and the API still answering. If anything is off, the
   `@down` section runs immediately and the check repeats.
6. **Problems** open a "health" issue; GitHub notifies you.

Undo by hand: Actions → "Database changes" → Run workflow → enter the version.
Worse cases: the dump from the run (`pg_restore`), the nightly backups (`scripts/restore-backup.mjs`).

## Rules that keep the live app working

- The app and the database must fit together in both directions while a change rolls out:
  **first add** (new column, new table: the old app ignores it), ship the app that uses it,
  **remove later** in a separate change once nothing uses the old thing.
- New tables get row level security in the same migration.
- Never put real data or secrets in a migration.

## One-time setup

GitHub secret `SUPABASE_DB_URL`: Supabase → Connect → "Session pooler" connection string, with
the database password filled in (Settings → Database → reset it if unknown; the app doesn't use it).
