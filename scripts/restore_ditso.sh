#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 || ! -f "$1" ]]; then
  echo "Usage: $0 /path/to/ditso_backup_YYYYMMDD_HHMMSS.tar.gz" >&2
  exit 1
fi

ARCHIVE="$1"
TMP_DIR="$(mktemp -d)"
PG_CONTAINER="kobobe-postgres-1"

trap 'rm -rf "${TMP_DIR}"' EXIT

echo "[1/5] Extracting backup archive..."
tar -xzf "${ARCHIVE}" -C "${TMP_DIR}"
BACKUP_DIR="$(find "${TMP_DIR}" -mindepth 1 -maxdepth 1 -type d | head -n 1)"

if [[ -z "${BACKUP_DIR}" || ! -f "${BACKUP_DIR}/postgres_all.sql.gz" ]]; then
  echo "Error: Invalid backup archive (missing postgres_all.sql.gz)." >&2
  exit 1
fi

echo "[2/5] Stopping Kobo frontend services during restore..."
cd "${HOME}/kobo-docker"
docker compose -p kobofe -f docker-compose.frontend.yml -f docker-compose.frontend.override.yml stop

echo "[3/5] Restoring PostgreSQL dump into ${PG_CONTAINER}..."
gunzip -c "${BACKUP_DIR}/postgres_all.sql.gz" \
  | docker exec -i "${PG_CONTAINER}" sh -c 'psql -U "${POSTGRES_USER:-kobo}" -d postgres'

echo "[4/5] Restoring Kobo configs and media volumes..."
cp -a "${BACKUP_DIR}/config/kobo-env/." "${HOME}/kobo-env/"
[[ -f "${BACKUP_DIR}/config/.run.conf" ]] && cp -a "${BACKUP_DIR}/config/.run.conf" "${HOME}/kobo-install-TCU-Ditso/.run.conf"
[[ -f "${BACKUP_DIR}/config/docker-compose.frontend.override.yml" ]] && \
  cp -a "${BACKUP_DIR}/config/docker-compose.frontend.override.yml" "${HOME}/kobo-docker/"
[[ -f "${BACKUP_DIR}/kobo_vols_media.tar.gz" ]] && \
  sudo tar -xzf "${BACKUP_DIR}/kobo_vols_media.tar.gz" -C "${HOME}/kobo-docker"

echo "[5/5] Restoring bind9 configuration, checking syntax, and restarting services..."
sudo cp -a "${BACKUP_DIR}/bind9/named.conf.options" /etc/bind/named.conf.options
sudo cp -a "${BACKUP_DIR}/bind9/named.conf.local" /etc/bind/named.conf.local
sudo cp -a "${BACKUP_DIR}/bind9/zones/." /etc/bind/zones/
sudo named-checkconf
sudo named-checkzone ditso.local /etc/bind/zones/db.ditso.local
sudo systemctl restart named

cd "${HOME}/kobo-docker"
docker compose -p kobofe -f docker-compose.frontend.yml -f docker-compose.frontend.override.yml up -d

echo "Restore complete. Verify at http://kf.ditso.local"
