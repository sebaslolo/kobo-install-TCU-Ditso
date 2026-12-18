#!/usr/bin/env bash
set -euo pipefail

BACKUP_ROOT="${HOME}/backups/ditso"
TIMESTAMP="$(date +%Y%m%d_%H%M%S)"
WORK_DIR="${BACKUP_ROOT}/ditso_backup_${TIMESTAMP}"
ARCHIVE="${BACKUP_ROOT}/ditso_backup_${TIMESTAMP}.tar.gz"
RETENTION_DAYS=14
PG_CONTAINER="kobobe-postgres-1"

mkdir -p "${WORK_DIR}/config" "${WORK_DIR}/bind9"

echo "[1/4] Dumping PostgreSQL from ${PG_CONTAINER}..."
docker exec "${PG_CONTAINER}" sh -c 'pg_dumpall -U "${POSTGRES_USER:-kobo}"' \
  | gzip > "${WORK_DIR}/postgres_all.sql.gz"

echo "[2/4] Backing up Kobo env, compose overrides, and uploaded media..."
cp -a "${HOME}/kobo-env" "${WORK_DIR}/config/kobo-env"
cp -a "${HOME}/kobo-install-TCU-Ditso/.run.conf" "${WORK_DIR}/config/.run.conf" 2>/dev/null || true
cp -a "${HOME}/kobo-docker/docker-compose.frontend.override.yml" "${WORK_DIR}/config/" 2>/dev/null || true

# Back up Kobo data/media volumes (excluding live db raw files since we use pg_dumpall)
if [[ -d "${HOME}/kobo-docker/.vols" ]]; then
  sudo tar -czf "${WORK_DIR}/kobo_vols_media.tar.gz" \
    --exclude="*/postgres*" \
    --exclude="*/redis*" \
    -C "${HOME}/kobo-docker" .vols
fi

echo "[3/4] Backing up bind9 configuration and zones..."
sudo cp -a /etc/bind/named.conf.options /etc/bind/named.conf.local /etc/bind/zones "${WORK_DIR}/bind9/"
sudo chown -R "$(id -u):$(id -g)" "${WORK_DIR}"

echo "[4/4] Creating final archive and pruning backups older than ${RETENTION_DAYS} days..."
tar -czf "${ARCHIVE}" -C "${BACKUP_ROOT}" "ditso_backup_${TIMESTAMP}"
rm -rf "${WORK_DIR}"

find "${BACKUP_ROOT}" -maxdepth 1 -name "ditso_backup_*.tar.gz" -mtime +"${RETENTION_DAYS}" -delete

echo "Backup complete: ${ARCHIVE} ($(du -h "${ARCHIVE}" | cut -f1))"
