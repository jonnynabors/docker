#!/usr/bin/env bash
# Nightly offsite backup of homelab config to R2 with restic. Run from cron; see README.
set -euo pipefail

cd "$(dirname "$0")/.."
set -a
. ./.env
set +a

: "${RESTIC_REPOSITORY:?set in .env}"
: "${RESTIC_PASSWORD:?set in .env}"
: "${R2_ACCESS_KEY_ID:?set in .env}"
: "${R2_SECRET_ACCESS_KEY:?set in .env}"

ROOT="$PWD"
# renovate: datasource=docker depName=restic/restic
RESTIC_VERSION="0.20.0"
VW_BACKUPS="${VAULTWARDEN_BACKUP_DIR:-$ROOT/vaultwarden/backups}"
# Apps with live SQLite databases; stopped briefly for a consistent copy. Pi-hole stays up (DNS).
STOP=(sonarr radarr prowlarr bazarr seerr jellyfin qbittorrent tunarr open-webui)

restic() {
  docker run --rm \
    -e RESTIC_REPOSITORY -e RESTIC_PASSWORD \
    -e AWS_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID" \
    -e AWS_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY" \
    -e AWS_DEFAULT_REGION=auto \
    -v "$ROOT:/src:ro" \
    -v "$VW_BACKUPS:/vw-backups:ro" \
    restic/restic:"$RESTIC_VERSION" "$@"
}

restic snapshots >/dev/null 2>&1 || restic init

# Consistent InnoDB dump without stopping RomM; the raw data dir is not backed up.
mkdir -p romm/db-dump
if docker compose ps --status running --services | grep -qx romm-db; then
  docker compose exec -T romm-db sh -c 'exec mariadb-dump --single-transaction -uroot -p"$MARIADB_ROOT_PASSWORD" romm' > romm/db-dump/romm.sql.tmp
  mv romm/db-dump/romm.sql.tmp romm/db-dump/romm.sql
fi

docker compose stop "${STOP[@]}"
trap 'docker compose start "${STOP[@]}"' EXIT

restic backup \
  --host homelab \
  --exclude '/src/media-stack/jellyfin/cache' \
  --exclude '/src/media-stack/jellyfin/transcodes' \
  --exclude '/src/media-stack/jellyfin/metadata' \
  --exclude '/src/media-stack/gluetun' \
  --exclude '/src/media-stack/*/MediaCover' \
  --exclude '/src/media-stack/*/logs' \
  --exclude '/src/media-stack/*/Backups' \
  --exclude '/src/media-stack/tunarr/data.ms' \
  --exclude '/src/media-stack/tunarr/ms-snapshots' \
  --exclude '/src/vaultwarden/data/db.sqlite3*' \
  --exclude '/src/vaultwarden/data/tmp' \
  /src/.env \
  /src/media-stack \
  /src/pihole/etc-pihole/pihole.toml \
  /src/pihole/etc-pihole/gravity.db \
  /src/pihole/etc-dnsmasq.d \
  /src/vaultwarden/data \
  /src/open-webui \
  /src/romm/assets \
  /src/romm/config \
  /src/romm/db-dump \
  /vw-backups

restic forget --keep-daily 7 --keep-weekly 4 --keep-monthly 6 --prune
