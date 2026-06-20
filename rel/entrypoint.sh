#!/bin/sh
# Release entrypoint. On `start`, migrations run as the OWNER role (DDL), then the
# long-running app boots as nerve_app — which can never bypass RLS (.docs/03).
set -e

if [ "$1" = "start" ]; then
  echo "Running migrations as the owner role..."
  NERVE_DB_ROLE=owner /app/bin/nerve eval "Nerve.Release.migrate()"
fi

exec /app/bin/nerve "$@"
