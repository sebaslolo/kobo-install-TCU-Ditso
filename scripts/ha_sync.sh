#!/usr/bin/env bash
set -euo pipefail

VIP="192.168.100.30"
MY_IP="$(ip -4 addr show enp0s3 | awk '/inet / && !/secondary/ {print $2}' | cut -d/ -f1 | head -n1)"
if [[ "${MY_IP}" == "192.168.100.26" ]]; then
  PEER="ditso@192.168.100.27"
else
  PEER="ditso@192.168.100.26"
fi

SYNC_DIR="${HOME}/ditso-ha-sync"
DB_DIR="${SYNC_DIR}/db"
mkdir -p "${DB_DIR}"

# Only the active MASTER (holding the VIP) pushes to the peer
if ! ip -4 addr show enp0s3 | grep -q "${VIP}"; then
  exit 0
fi

# Skip if peer is currently offline
ssh -o ConnectTimeout=3 -o BatchMode=yes "${PEER}" true 2>/dev/null || {
  echo "$(date '+%F %T') - Peer ${PEER} unreachable; skipping push." >> "${SYNC_DIR}/sync.log"
  exit 0
}

PG_CONTAINER="kobobe-postgres-1"
MONGO_CONTAINER="$(docker ps --format '{{.Names}}' | grep -m1 'mongo')"

docker exec "${PG_CONTAINER}" pg_dumpall --clean --if-exists -U kobo | gzip > "${DB_DIR}/postgres_latest.sql.gz"
docker exec "${MONGO_CONTAINER}" sh -c \
  'mongodump --username "$MONGO_INITDB_ROOT_USERNAME" --password "$MONGO_INITDB_ROOT_PASSWORD" --authenticationDatabase admin --archive --gzip' \
  > "${DB_DIR}/mongo_latest.archive.gz"

gzip -t "${DB_DIR}/postgres_latest.sql.gz"
gzip -t "${DB_DIR}/mongo_latest.archive.gz"

ssh "${PEER}" "mkdir -p ~/ditso-ha-sync/db"
rsync -az "${DB_DIR}/postgres_latest.sql.gz" "${DB_DIR}/mongo_latest.archive.gz" "${PEER}:${DB_DIR}/"
rsync -az --no-owner --no-group "${HOME}/kobo-docker/.vols/kobocat_media_uploads/" "${PEER}:${HOME}/kobo-docker/.vols/kobocat_media_uploads/"
echo "$(date '+%F %T') - Pushed DB dumps to ${PEER} (MASTER=${MY_IP})" >> "${SYNC_DIR}/sync.log"
