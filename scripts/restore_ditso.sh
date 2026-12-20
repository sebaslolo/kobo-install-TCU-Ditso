#!/usr/bin/env bash
set -euo pipefail

STANDBY_MODE=false
if [[ "${1:-}" == "--standby" ]]; then
  STANDBY_MODE=true
  shift
fi

if [[ $# -lt 1 || $# -gt 2 || ! -f "$1" ]]; then
  echo "Usage: $0 [--standby] /path/to/ditso_backup_YYYYMMDD_HHMMSS.tar.gz [/path/to/mongo_latest.archive.gz]" >&2
  exit 1
fi

ARCHIVE="$1"
MONGO_ARCHIVE="${2:-${HOME}/ditso-ha-sync/db/mongo_latest.archive.gz}"
TMP_DIR="$(mktemp -d)"
PG_CONTAINER="kobobe-postgres-1"
MONGO_CONTAINER="$(docker ps --format '{{.Names}}' | grep -m1 'mongo' || true)"

trap 'rm -rf "${TMP_DIR}"' EXIT

echo "[1/6] Extracting backup archive..."
tar -xzf "${ARCHIVE}" -C "${TMP_DIR}"
BACKUP_DIR="$(find "${TMP_DIR}" -mindepth 1 -maxdepth 1 -type d | head -n 1)"

if [[ -z "${BACKUP_DIR}" || ! -f "${BACKUP_DIR}/postgres_all.sql.gz" ]]; then
  echo "Error: Invalid backup archive (missing postgres_all.sql.gz)." >&2
  exit 1
fi

echo "[2/6] Stopping Kobo frontend services during restore..."
cd "${HOME}/kobo-docker"
docker compose -p kobofe -f docker-compose.frontend.yml -f docker-compose.frontend.override.yml stop

echo "[3/6] Restoring PostgreSQL dump into ${PG_CONTAINER}..."
gunzip -c "${BACKUP_DIR}/postgres_all.sql.gz" \
  | docker exec -i "${PG_CONTAINER}" sh -c 'psql -U "${POSTGRES_USER:-kobo}" -d postgres'

echo "[4/6] Restoring MongoDB archive (if available)..."
if [[ -f "${MONGO_ARCHIVE}" && -n "${MONGO_CONTAINER}" ]]; then
  gzip -t "${MONGO_ARCHIVE}"
  docker exec -i "${MONGO_CONTAINER}" sh -c \
    'mongorestore --username "$MONGO_INITDB_ROOT_USERNAME" --password "$MONGO_INITDB_ROOT_PASSWORD" --authenticationDatabase admin --archive --gzip --drop' \
    < "${MONGO_ARCHIVE}"
  echo "MongoDB restored from ${MONGO_ARCHIVE}."
else
  echo "Skipping MongoDB restore (archive or container not found)."
fi

echo "[5/6] Restoring Kobo configs and media volumes..."
cp -a "${BACKUP_DIR}/config/kobo-env/." "${HOME}/kobo-env/"
[[ -f "${BACKUP_DIR}/config/.run.conf" ]] && cp -a "${BACKUP_DIR}/config/.run.conf" "${HOME}/kobo-install-TCU-Ditso/.run.conf"
[[ -f "${BACKUP_DIR}/config/docker-compose.frontend.override.yml" ]] && \
  cp -a "${BACKUP_DIR}/config/docker-compose.frontend.override.yml" "${HOME}/kobo-docker/"
[[ -f "${BACKUP_DIR}/kobo_vols_media.tar.gz" ]] && \
  sudo tar -xzf "${BACKUP_DIR}/kobo_vols_media.tar.gz" -C "${HOME}/kobo-docker"

echo "[6/6] Restoring bind9 (skipped in --standby mode) and restarting Kobo..."
if [[ "${STANDBY_MODE}" == "false" ]]; then
  sudo cp -a "${BACKUP_DIR}/bind9/named.conf.options" /etc/bind/named.conf.options
  sudo cp -a "${BACKUP_DIR}/bind9/named.conf.local" /etc/bind/named.conf.local
  sudo cp -a "${BACKUP_DIR}/bind9/zones/." /etc/bind/zones/
  sudo named-checkconf
  sudo named-checkzone ditso.local /etc/bind/zones/db.ditso.local
  sudo systemctl restart named
else
  echo "Standby mode: keeping existing slave bind9 config untouched."
fi

cd "${HOME}/kobo-docker"
docker compose -p kobofe -f docker-compose.frontend.yml -f docker-compose.frontend.override.yml up -d

echo "Restore complete. Verify at http://kf.ditso.local"
