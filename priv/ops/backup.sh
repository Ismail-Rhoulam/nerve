#!/usr/bin/env bash
# Nerve backup — logical dump + base backup to SEPARATE storage from week one
# (.docs/06). Run from cron on the host; ship BACKUP_DIR off-box (e.g. to object
# storage on another provider) so a box loss is survivable.
#
#   PITR: set the db's archive_mode=on + archive_command to copy WAL into
#   BACKUP_DIR/wal, then a base backup + the WAL stream gives point-in-time restore.
#   This script takes the periodic base backup + a logical dump; pair with WAL archiving.
set -euo pipefail

DB_CONTAINER="${DB_CONTAINER:-nerve-db-1}"
DB_NAME="${POSTGRES_DB:-nerve}"
BACKUP_DIR="${BACKUP_DIR:-/var/backups/nerve}"
RETENTION_DAYS="${RETENTION_DAYS:-14}"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"

mkdir -p "$BACKUP_DIR/dumps" "$BACKUP_DIR/base"

echo "[$(date -u)] logical dump → $BACKUP_DIR/dumps/nerve-$STAMP.dump"
docker exec -e PGPASSWORD="${POSTGRES_PASSWORD:?set POSTGRES_PASSWORD}" "$DB_CONTAINER" \
  pg_dump -U postgres -d "$DB_NAME" -Fc \
  > "$BACKUP_DIR/dumps/nerve-$STAMP.dump"

echo "[$(date -u)] base backup → $BACKUP_DIR/base/$STAMP"
docker exec -e PGPASSWORD="${POSTGRES_PASSWORD}" "$DB_CONTAINER" \
  pg_basebackup -U postgres -D - -Ft -z -Xs \
  > "$BACKUP_DIR/base/base-$STAMP.tar.gz"

echo "[$(date -u)] pruning backups older than ${RETENTION_DAYS}d"
find "$BACKUP_DIR/dumps" -name 'nerve-*.dump' -mtime +"$RETENTION_DAYS" -delete
find "$BACKUP_DIR/base" -name 'base-*.tar.gz' -mtime +"$RETENTION_DAYS" -delete

echo "[$(date -u)] done. SHIP $BACKUP_DIR OFF-BOX."
