#!/usr/bin/env bash
# A throwaway local copy of the database's structure (no data), for trying migrations and database
# functions before a pull request: Postgres 16 with stand-ins for Supabase (supabase/dev/stubs.sql),
# then the setup files in the order the README gives, then every migration (scripts/migrate.mjs).
#
#   scripts/local-db.sh            start it (port 55432) and print the connection string
#   scripts/local-db.sh stop       stop and delete it
#
# Then e.g.: psql "$(scripts/local-db.sh url)" -c 'select public.feedback_pipeline()'
set -euo pipefail
cd "$(dirname "$0")/.."
PORT=${LOCAL_DB_PORT:-55432}
DIR=${LOCAL_DB_DIR:-/tmp/manaledger-local-db}
URL="postgresql://postgres@localhost:$PORT/postgres"
BIN=$(ls -d /usr/lib/postgresql/*/bin 2>/dev/null | sort -V | tail -1)
as_pg() { if [ "$(id -u)" = 0 ]; then su postgres -c "$*"; else bash -c "$*"; fi; }

case "${1:-start}" in
  url) echo "$URL"; exit 0 ;;
  stop)
    [ -f "$DIR/postmaster.pid" ] && kill "$(head -1 "$DIR/postmaster.pid")" 2>/dev/null || true
    sleep 1; rm -rf "$DIR"; echo "stopped"; exit 0 ;;
esac

[ -n "$BIN" ] || { echo "Postgres is not installed (apt-get install postgresql)"; exit 1; }
# pg_cron and pg_net don't exist here: empty stand-in extensions, so "create extension" works
# (their functions come from supabase/dev/stubs.sql). Needs write access to Postgres's share dir.
EXT=$("$BIN/pg_config" --sharedir 2>/dev/null || echo /usr/share/postgresql/$(basename "$(dirname "$BIN")"))/extension
for e in pg_cron pg_net; do
  if [ ! -f "$EXT/$e.control" ]; then
    printf "comment = 'local stand-in (manaledger scripts/local-db.sh)'\ndefault_version = '0.0'\nrelocatable = true\n" > "$EXT/$e.control"
    echo "-- stand-in: see supabase/dev/stubs.sql" > "$EXT/$e--0.0.sql"
  fi
done
if [ -f "$DIR/postmaster.pid" ]; then echo "already running: $URL"; exit 0; fi
mkdir -p "$DIR"; [ "$(id -u)" = 0 ] && chown postgres "$DIR"
as_pg "$BIN/initdb -D $DIR -A trust -U postgres >/dev/null"
as_pg "$BIN/pg_ctl -D $DIR -o '-p $PORT -k /tmp' -l $DIR/log start >/dev/null"
for i in $(seq 1 30); do psql "$URL" -qc 'select 1' >/dev/null 2>&1 && break; sleep 0.5; done

run() { psql "$URL" -q -v ON_ERROR_STOP=1 -f "$1" >/dev/null 2>"$DIR/err" || { echo "failed: $1"; cat "$DIR/err"; exit 1; }; }
run supabase/dev/stubs.sql
for f in schema invites hardening backups prices update-2026-10-21 upkeep feedback-to-github feedback-inbox feedback-share-push; do
  run "supabase/$f.sql"
done
SUPABASE_DB_URL="$URL" node scripts/migrate.mjs apply | grep -v '^$' | sed 's/^/  /'
echo "ready: $URL"
