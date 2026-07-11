#!/bin/sh
# Release entrypoint. Migrations run as owner; the app runs as nerve_app.
set -e

if [ "$1" = "start" ]; then
  echo "Running migrations as the owner role..."
  NERVE_DB_ROLE=owner /app/bin/nerve eval "Nerve.Release.migrate()"
fi

exec /app/bin/nerve "$@"
