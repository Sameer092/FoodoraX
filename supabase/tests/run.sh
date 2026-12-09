#!/usr/bin/env bash
# Applies every migration to a throwaway Postgres and runs the behaviour
# tests in behaviour.sql as several different users.
#
#   supabase/tests/run.sh                 # creates and removes a local cluster
#   DATABASE_URL=postgres://... run.sh    # uses an EMPTY database you provide
#
# Never point DATABASE_URL at a real Supabase project: the script creates
# stand-in roles and an auth schema, and the tests write data.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
MIGRATIONS="${MIGRATIONS_DIR:-$HERE/../migrations}"
CLUSTER=""

cleanup() {
  if [ -n "$CLUSTER" ]; then
    pg_ctl -D "$CLUSTER/data" -m immediate stop >/dev/null 2>&1 || true
    rm -rf "$CLUSTER"
  fi
}
trap cleanup EXIT

if [ -z "${DATABASE_URL:-}" ]; then
  CLUSTER="$(mktemp -d "${TMPDIR:-/tmp}/foodorax-pg.XXXXXX")"
  PORT="${PGTEST_PORT:-54329}"
  initdb -D "$CLUSTER/data" -U postgres -A trust >/dev/null
  pg_ctl -D "$CLUSTER/data" -o "-p $PORT -c listen_addresses='' -k $CLUSTER" -l "$CLUSTER/log" -w start >/dev/null
  DATABASE_URL="postgresql://postgres@/postgres?host=$CLUSTER&port=$PORT"
fi

run() { psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q -X "$@"; }

echo "== stand-ins"
run -f "$HERE/00_supabase_standin.sql" >/dev/null

for f in "$MIGRATIONS"/*.sql; do
  echo "== $(basename "$f")"
  run -f "$f" >/dev/null
done

LAST="$(ls "$MIGRATIONS"/*.sql | tail -1)"
echo "== $(basename "$LAST") (second time, must be re-runnable)"
run -f "$LAST" >/dev/null

echo "== behaviour tests"
run -f "$HERE/behaviour.sql"
