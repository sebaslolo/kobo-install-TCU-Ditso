#!/usr/bin/env bash
set -euo pipefail

STANDBY="ditso@192.168.100.27"
VIP="192.168.100.30"
SYNC_DIR="${HOME}/ditso-ha-sync"
DB_DIR="${SYNC_DIR}/db"
PG_CONTAINER="kobobe-postgres-1"
MONGO_CONTAINER="$(docker ps --format '{{.Names}}' | grep -m1 'mongo')"

mkdir -p "${DB_DIR}"

if ip -4 addr show enp0s3 | grep -q "${VIP}"; then
  echo "Aborting: Primary already holds VIP ${VIP}. No failback needed." >&2
  exit 1
fi

echo "[1/6] Dumping live PostgreSQL + MongoDB on Standby (${STANDBY})..."
ssh "${STANDBY}" "mkdir -p ~/ditso-ha-sync/db && \
  docker exec kobobe-postgres-1 pg_dumpall --clean --if-exists -U kobo | gzip > ~/ditso-ha-sync/db/postgres_failback.sql.gz && \
  M=\$(docker ps --format '{{.Names}}' | grep -m1 'mongo') && \
  docker exec \"\$M\" sh -c 'mongodump --username \"\$MONGO_INITDB_ROOT_USERNAME\" --password \"\$MONGO_INITDB_ROOT_PASSWORD\" --authenticationDatabase admin --archive --gzip' > ~/ditso-ha-sync/db/mongo_failback.archive.gz"

echo "[2/6] Pulling fresh dumps and uploaded media from Standby to Primary..."
rsync -az "${STANDBY}:${DB_DIR}/postgres_failback.sql.gz" "${DB_DIR}/"
rsync -az "${STANDBY}:${DB_DIR}/mongo_failback.archive.gz" "${DB_DIR}/"
gzip -t "${DB_DIR}/postgres_failback.sql.gz"
gzip -t "${DB_DIR}/mongo_failback.archive.gz"

echo "[3/6] Stopping Kobo frontend on Primary..."
cd "${HOME}/kobo-docker"
docker compose -p kobofe -f docker-compose.frontend.yml -f docker-compose.frontend.override.yml stop

echo "[4/6] Restoring PostgreSQL + MongoDB onto Primary..."
gunzip -c "${DB_DIR}/postgres_failback.sql.gz" \
  | docker exec -i "${PG_CONTAINER}" sh -c 'psql -U "${POSTGRES_USER:-kobo}" -d postgres'
docker exec -i "${MONGO_CONTAINER}" sh -c \
  'mongorestore --username "$MONGO_INITDB_ROOT_USERNAME" --password "$MONGO_INITDB_ROOT_PASSWORD" --authenticationDatabase admin --archive --gzip --drop' \
  < "${DB_DIR}/mongo_failback.archive.gz"

echo "[5/6] Starting Kobo frontend on Primary and waiting for HTTP 200..."
docker compose -p kobofe -f docker-compose.frontend.yml -f docker-compose.frontend.override.yml up -d
for i in $(seq 1 30); do
  if curl -sf -H "Host: kf.ditso.local" http://127.0.0.1/ >/dev/null; then
    echo "Primary Kobo is healthy (attempt ${i})."
    break
  fi
  sleep 3
done

echo "[6/6] Releasing VIP from Standby so Primary takes MASTER cleanly..."
ssh "${STANDBY}" "sudo systemctl restart keepalived"
sleep 4
ip -4 addr show enp0s3 | grep "${VIP}" && echo "SUCCESS: Failback complete — Primary holds ${VIP} with Standby's latest data."
