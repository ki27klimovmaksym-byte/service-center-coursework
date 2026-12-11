#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
: "${NEON_DATABASE_URL:?Set the direct Neon administrator connection string in the environment}"
case "$NEON_DATABASE_URL" in
    *-pooler.*) printf '%s\n' 'Міграція потребує прямого підключення Neon.' >&2; exit 1 ;;
esac
psql --dbname="$NEON_DATABASE_URL" -X -v ON_ERROR_STOP=1 -f scripts/migrate.psql -f sql/demo_data.sql -f scripts/teacher_ro.psql
