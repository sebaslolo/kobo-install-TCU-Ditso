#!/bin/bash
set -euo pipefail

STANDBY="ditso@192.168.100.27"
SYNC_DIR="$HOME/ditso-ha-sync"
DB_DIR="$SYNC_DIR/db"
mkdir -p "$DB_DIR"

PG_CONTAINER=$(docker ps --format '{{.Names}}' | grep -m1 'postgres')
MONGO_CONTAINER=$(docker ps --format '{{.Names}}' | grep -m1 'mongo')

# 1. Safe live database dumps
docker exec "$PG_CONTAINER" pg_dumpall -U kobo | gzip > "$DB_DIR/postgres_latest.sql.gz"
docker exec "$MONGO_CONTAINER" sh -c 'mongodump --username "$MONGO_INITDB_ROOT_USERNAME" --password "$MONGO_INITDB_ROOT_PASSWORD" --authenticationDatabase admin --archive --gzip' > "$DB_DIR/mongo_latest.archive.gz"

# 2. Sync DB dumps + configs/branding/scripts to Standby
rsync -az --delete "$DB_DIR/" "$STANDBY:$DB_DIR/"
rsync -az --delete "$HOME/kobo-install-TCU-Ditso/branding/" "$STANDBY:$HOME/kobo-install-TCU-Ditso/branding/"
rsync -az --delete "$HOME/kobo-install-TCU-Ditso/scripts/" "$STANDBY:$HOME/kobo-install-TCU-Ditso/scripts/"
rsync -az "$HOME/kobo-env/envfiles/" "$STANDBY:$HOME/kobo-env/envfiles/"

date '+%F %T - Sync completed' >> "$SYNC_DIR/sync.log"
