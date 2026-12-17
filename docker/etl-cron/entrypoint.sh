#!/usr/bin/env bash
# Persist the connection environment for cron jobs, then run cron in the foreground.
set -euo pipefail
{
  for v in PGHOST PGPORT PGUSER PGPASSWORD PGDATABASE POSTGRES_USER POSTGRES_DB; do
    [[ -n "${!v:-}" ]] && printf 'export %s=%q\n' "$v" "${!v}"
  done
} > /etc/microdw.env
chmod 600 /etc/microdw.env
echo "microdw etl-cron started; schedule:"; grep -v '^#' /etc/cron.d/microdw-etl
exec cron -f
