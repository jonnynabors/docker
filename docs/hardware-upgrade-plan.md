# Hardware upgrade and new services plan

Runbook for adding a 6 TB drive and 8 GB RAM, then Immich, Frigate and Endurain. Tick items off as they are done. Agents: follow the order, verify each phase before the next, and never wipe a disk before its copy is verified.

## Target layout

| Disk | Mount | Holds |
|---|---|---|
| 6 TB ST6000NM0115 | `/mnt/data` | `downloads/`, `tv/`, `movies/`, Immich library, Endurain data |
| 3 TB ST3000DM001 (refurbished, poor failure record) | `/mnt/cctv` | Frigate recordings only |
| 238 GB NVMe (boot, `/`) | `/` | Docker volumes, `./media-stack/*` configs, Immich Postgres, Frigate DB, Endurain DB |

Rules:

- `downloads/`, `tv/` and `movies/` must stay on one filesystem, or hardlinks (and seeding) break.
- Irreplaceable data (photos, configs, Vaultwarden) goes on the 6 TB and has an off-site copy. The 3 TB holds only replaceable data.
- Databases live on the NVMe, never on a spinning disk.
- No RAID: the drives differ in size and RAID is not a backup.
- Today the 3 TB is `/mnt/storage` (`/dev/sda1`, ext4). SMART was clean at last check (0 reallocated, pending and uncorrectable sectors, 1,280 power-on hours).

## Phase 1: Hardware

- [ ] Install the 8 GB RAM; confirm with `free -h` (expect about 16 GB).
- [ ] Install the 6 TB drive; confirm it appears in `lsblk`.
- [ ] Connect the homelab by Ethernet. It is on Wi-Fi (`wlo1`) today; do this before any cameras are added.
- [ ] Update the Pi-hole static address, router DHCP reservation and Tailscale subnet route if the LAN IP or interface changes.

## Phase 2: Disk health

- [ ] Install `smartmontools` and enable `smartd` for both drives (and the NVMe).
- [ ] Schedule a short self-test weekly and a long self-test monthly.
- [ ] Send `smartd` alerts to ntfy or email.
- [ ] Record baseline SMART values for both drives in this file.

## Phase 3: Prepare the 6 TB drive

- [ ] Partition and format ext4: `sudo mkfs.ext4 -L data /dev/sdX1`.
- [ ] Create `/mnt/data` and mount by UUID in `/etc/fstab` with `nofail`: `UUID=<uuid> /mnt/data ext4 defaults,nofail 0 2`.
- [ ] `sudo systemctl daemon-reload && sudo mount -a`, confirm with `df -h /mnt/data`.
- [ ] Confirm the existing `/mnt/storage` fstab line also has `nofail`.
- [ ] Make sure Docker cannot start containers against an unmounted path (an unmounted disk must not silently write to the root disk). Consider `RequiresMountsFor=/mnt/data` on the docker service via a drop-in.

## Phase 4: Migrate media to the 6 TB

- [ ] Take a fresh backup (`scripts/backup.sh`) and note current usage: `df -h /mnt/storage` (about 977 GB used at last check).
- [ ] Stop the media stack: `docker compose stop qbittorrent sonarr radarr jellyfin bazarr tunarr`.
- [ ] Copy preserving hardlinks: `sudo rsync -aHAX --info=progress2 /mnt/storage/ /mnt/data/`. The `-H` is essential; without it every seeded file is duplicated.
- [ ] Verify: file counts match, `du -s` roughly equal, and hardlink counts are preserved (`find /mnt/data/tv -type f -links 2 | wc -l` matches the same command on `/mnt/storage/tv`).
- [ ] Set `MEDIA_ROOT=/mnt/data` in `.env` and `docker compose up -d`.
- [ ] Check qBittorrent shows all torrents with no missing files, run Force Recheck on a sample, and confirm Sonarr and Radarr show no missing files.
- [ ] Run Jellyfin Scan All Libraries.
- [ ] Keep the old `/mnt/storage` data untouched for at least a week before reuse.

## Phase 5: Reuse the 3 TB for CCTV

Only after Phase 4 is verified and the stack has run cleanly for a week.

- [ ] Wipe and format the 3 TB ext4, label `cctv`.
- [ ] Mount at `/mnt/cctv` by UUID with `nofail`.
- [ ] Remove the old `/mnt/storage` fstab entry.

## Phase 6: Torrent client settings

- [ ] qBittorrent: no seeding limit that removes the torrent or its content (a limit deleted the Jujutsu Kaisen download on 2026-11-29). Use "Pause torrent" at most.
- [ ] Add a `ratio` category with its own save path (for example `/downloads/ratio`) for torrents not meant to be imported.
- [ ] Confirm Remove Completed is off in Sonarr and Radarr download client settings.

## Phase 7: Immich

- [ ] Add Immich services to `docker-compose.yml`: server, machine-learning, redis (valkey), Postgres with the vector extension image Immich requires.
- [ ] Postgres data on the NVMe (for example `./immich/postgres`), not on a spinning disk.
- [ ] Photo library at `/mnt/data/photos`.
- [ ] Pin image versions; check the current Immich release notes for the required Postgres image.
- [ ] Add a Caddy site (for example `photos.rackcellar.com`) and Pi-hole record.
- [ ] Add `/mnt/data/photos` and the Immich DB dump to the off-site backup in `scripts/backup.sh` (the existing backup covers configs and Vaultwarden only).
- [ ] Set a memory limit for the machine-learning container.
- [ ] Test a restore of one photo and the database.

## Phase 8: Frigate

- [ ] Plug the Coral USB accelerator into a USB 3 port; confirm with `lsusb`.
- [ ] Add a Frigate service with `/dev/bus/usb` passed through, the NVIDIA GPU for ffmpeg decoding only, and `/mnt/cctv` as the recordings mount.
- [ ] Frigate config and database on the NVMe (`./frigate/config`).
- [ ] Detect on a low-resolution stream, record the main stream, set per-camera.
- [ ] Add one camera first; measure disk use for several days, then set retention days so `/mnt/cctv` never fills (a 4 MP camera at about 4 Mbps writes roughly 40 GB per day).
- [ ] PoE cameras on a switch with no internet access; a separate VLAN if possible.
- [ ] Add a Caddy site and Pi-hole record; add Frigate to Tailscale access.
- [ ] Add more cameras over time; recheck retention each time.

## Phase 9: Endurain

- [ ] Add Endurain and its database to `docker-compose.yml`, database on the NVMe, any uploaded activity files on `/mnt/data`.
- [ ] Pin the image version; add a Caddy site and Pi-hole record.
- [ ] Include its database in the off-site backup.

## Phase 10: Resource tuning and monitoring

- [ ] With 16 GB RAM, review the memory limits in `docker-compose.yml` against `docker stats` (current limits: qbittorrent 1g, sonarr 768m, radarr 768m, jellyfin 2g, ollama 3g, open-webui 2g).
- [ ] Reconsider whether Ollama stays given Immich ML and Frigate load.
- [ ] Add Uptime Kuma and ntfy (see `future-improvements.md`), including a heartbeat from `scripts/backup.sh`.
- [ ] Add disk-usage alerts for `/`, `/mnt/data` and `/mnt/cctv`.

## Phase 11: Documentation

- [ ] Update the README storage section and `MEDIA_ROOT` description.
- [ ] Move completed items out of `future-improvements.md`.
- [ ] Commit the compose, `.env.example` and script changes.
