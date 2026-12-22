# Homelab

Single Docker Compose project (`homelab`) running DNS, a reverse proxy, and a VPN-routed media stack.

## Architecture

```mermaid
flowchart LR
    LAN([LAN clients])
    Mullvad[(Mullvad WireGuard)]
    R2[(Cloudflare R2)]

    subgraph host[Docker host]
        pihole[Pi-hole<br/>DNS :53, UI :8080]
        caddy[Caddy<br/>:80 / :443]
        seerr[Seerr :5055]
        vault[Vaultwarden :80]
        webui[Open WebUI :8080]
        ollama[Ollama :11434<br/>GPU]
        tunarr[Tunarr :8000<br/>NVENC]
        romm[RomM :8080<br/>+ MariaDB]
        backup[restic backup<br/>nightly cron]

        subgraph vpn[gluetun network namespace]
            gluetun{{gluetun}}
            jellyfin[Jellyfin :8096]
            qbit[qBittorrent :8112]
            radarr[Radarr :7878]
            sonarr[Sonarr :8989]
            prowlarr[Prowlarr :9696]
            flaresolverr[FlareSolverr :8191]
            bazarr[Bazarr :6767]
        end
    end

    LAN -- DNS --> pihole
    LAN -- "*.rackcellar.com" --> caddy
    caddy --> pihole
    caddy --> seerr
    caddy --> vault
    caddy --> webui
    webui --> ollama
    caddy --> tunarr
    caddy --> romm
    jellyfin -- Live TV M3U/XMLTV --> tunarr
    tunarr -- media source --> jellyfin
    prowlarr -- Cloudflare proxy --> flaresolverr
    backup -- configs --> R2
    caddy -- via gluetun ports --> jellyfin & qbit & radarr & sonarr & prowlarr & bazarr
    gluetun == tunnel ==> Mullvad
```

## Services

| Service     | URL                               | Behind VPN |
| ----------- | --------------------------------- | ---------- |
| Pi-hole     | `pihole.rackcellar.com` (`:8080`) | no         |
| Jellyfin    | `jellyfin.rackcellar.com`         | yes        |
| qBittorrent | `torrent.rackcellar.com`          | yes        |
| Radarr      | `radarr.rackcellar.com`           | yes        |
| Sonarr      | `sonarr.rackcellar.com`           | yes        |
| Prowlarr    | `prowlarr.rackcellar.com`         | yes        |
| Bazarr      | `bazarr.rackcellar.com`           | yes        |
| FlareSolverr | internal only (`localhost:8191`) | yes        |
| Seerr       | `seerr.rackcellar.com`            | no         |
| Vaultwarden | `vault.rackcellar.com`            | no         |
| Open WebUI  | `ai.rackcellar.com`               | no         |
| Tunarr      | `tv.rackcellar.com`               | no         |
| RomM        | `romm.rackcellar.com`             | no         |

Services behind the VPN use `network_mode: service:gluetun`, so their ports are published on `gluetun`. They restart with it (`depends_on` with `restart: true`).

### Tunarr

Runs outside the VPN with NVENC on the GPU (shared with Jellyfin transcodes). Config lives in `media-stack/tunarr` (included in the backup, minus the regenerable search index). In Jellyfin, add a Live TV tuner (M3U) and a guide provider (XMLTV) from Tunarr at `http://tunarr:8000`. Add a Pi-hole record for `tv.rackcellar.com`.

### Local LLM (Open WebUI + Ollama)

Ollama runs the model on the GPU and Open WebUI is the chat UI at `ai.rackcellar.com`. Chat history, assistants and knowledge bases live in `open-webui/` (included in the backup); downloaded models live in `ollama/` (not backed up).

1. Add a Pi-hole local DNS record: `ai.rackcellar.com` -> host LAN IP.
2. Start it: `docker compose up -d ollama open-webui`.
3. Pull a chat model and the embedding model (8GB VRAM fits a 7B to 8B model):

   ```sh
   docker compose exec ollama ollama pull llama3.1:8b
   docker compose exec ollama ollama pull nomic-embed-text
   ```

4. Set `OPENWEBUI_SIGNUPS_ALLOWED=true` in `.env`, recreate `open-webui`, create your account, then remove it and recreate again.
5. In Open WebUI: Workspace > Knowledge to upload guides and notes, then Workspace > Models to create an assistant with a system prompt and the knowledge attached.

`open-webui` is capped at 2GB RAM and Ollama unloads the model after 5 idle minutes so Jellyfin and Tunarr can use the GPU.

### RomM (ROM library and handheld sync)

RomM manages the ROM library at `romm.rackcellar.com` and syncs games and saves to a Retroid Pocket through Argosy, RomM's Android client. Argosy talks to RomM directly over HTTPS, so away from home it works through Tailscale (the same subnet route and split DNS as Vaultwarden); nothing is exposed to the internet.

The library lives in `${MEDIA_ROOT}/romm` (default `/mnt/storage/romm`) and uses RomM's default layout: `roms/<platform>/<game>` and `bios/<platform>/`. Platform folder names follow RomM's slugs (`gba`, `snes`, `psx`, ...). Saves and states are in `romm/assets` and config in `romm/config`; both, plus a nightly MariaDB dump, are in the offsite backup. The ROMs themselves are not backed up.

1. Add a Pi-hole local DNS record: `romm.rackcellar.com` -> host LAN IP.
2. Generate the secrets and fill in the `ROMM_*` variables in `.env`:

   ```sh
   openssl rand -hex 32   # ROMM_AUTH_SECRET_KEY
   openssl rand -base64 24   # ROMM_DB_PASSWORD and ROMM_DB_ROOT_PASSWORD
   ```

   For cover art and metadata, add an [IGDB](https://api-docs.igdb.com/#account-creation) client id and secret (free Twitch developer account); ScreenScraper, SteamGridDB and RetroAchievements keys are optional. Hasheous needs no key.
3. Create the folders and start it:

   ```sh
   mkdir -p romm/assets romm/config romm/resources romm/redis-data "${MEDIA_ROOT:-/mnt/storage}/romm/roms" "${MEDIA_ROOT:-/mnt/storage}/romm/bios"
   docker compose up -d --build caddy romm romm-db
   docker compose exec romm id
   ```

   If the `uid` is not your user, `sudo chown -R <uid>:<gid> romm/assets romm/config romm/resources romm/redis-data` so uploads and saves can be written.
4. Open `https://romm.rackcellar.com`, create the admin account in the setup wizard, then put ROMs in `roms/<platform>/` and run a scan.
5. On the Retroid Pocket: install [Tailscale](https://tailscale.com/download/android) and the latest Argosy APK from its [releases page](https://github.com/rommapp/argosy-launcher/releases/latest), install your emulators (RetroArch and standalone emulators are auto-detected), then follow Argosy's setup wizard and sign in to `https://romm.rackcellar.com`. Argosy syncs saves both ways and warns on conflicts.

`romm` is capped at 1GB RAM and `romm-db` at 512MB.

## Setup

Requires Docker Compose 2.17 or newer.

1. Create the env file and fill it in:

   ```sh
   cp .env.example .env
   ```

   | Variable                | Required | Description                                                                 |
   | ----------------------- | -------- | --------------------------------------------------------------------------- |
   | `WIREGUARD_PRIVATE_KEY` | yes      | Mullvad WireGuard private key                                               |
   | `WIREGUARD_ADDRESSES`   | yes      | Mullvad WireGuard address                                                   |
   | `PIHOLE_PASSWORD`       | yes      | Pi-hole web UI password                                                     |
   | `MEDIA_ROOT`            | no       | Media library root, default `/mnt/storage` (needs a `downloads/` subfolder) |
   | `ROMM_AUTH_SECRET_KEY`, `ROMM_DB_PASSWORD`, `ROMM_DB_ROOT_PASSWORD` | yes | RomM secrets (see RomM above) |

2. Start everything from the repo root:

   ```sh
   docker compose up -d
   ```

3. Point the router's DNS (or individual clients) at the host, and add a Pi-hole local DNS record for each `*.rackcellar.com` name pointing at the host IP.

## Layout

| Path                                            | Purpose                                                 |
| ----------------------------------------------- | ------------------------------------------------------- |
| `docker-compose.yml`                            | All services                                            |
| `caddy/Caddyfile`                               | Reverse proxy routes (wildcard `*.rackcellar.com` cert) |
| `media-stack/`, `pihole/etc-*`, `caddy/caddy_*` | Runtime state, git-ignored                              |
| `.env`                                          | Secrets, git-ignored                                    |

## Vaultwarden

`vault.rackcellar.com` is served by Caddy with a real Let's Encrypt cert (DNS-01 via Cloudflare), so no CA trust is needed on clients. The name has no public DNS record; it only resolves through Pi-hole.

1. Create a Cloudflare API token (`Zone:DNS:Edit`, scoped to `rackcellar.com`) and set `CF_API_TOKEN` in `.env`.
2. Add a Pi-hole local DNS record: `vault.rackcellar.com` -> host LAN IP.
3. Build and start: `docker compose up -d --build caddy vaultwarden`.
4. Set `VAULTWARDEN_SIGNUPS_ALLOWED=true`, recreate `vaultwarden`, create your account, then remove it and recreate again.
5. Away from home: on the host run `tailscale up --advertise-routes=192.168.68.0/24`, approve the route in the Tailscale admin console, and add Pi-hole as a Tailscale DNS nameserver restricted (split DNS) to `rackcellar.com`.

Backups: `vaultwarden-backup` writes a consistent `db-YYYY-MM-DD.sqlite3` snapshot daily (30 days kept) to `VAULTWARDEN_BACKUP_DIR` (default `./vaultwarden/backups`, same disk). Point it at another disk if you can; the offsite job below copies it to R2. To restore, stop `vaultwarden` and copy a snapshot over `vaultwarden/data/db.sqlite3`.

## Offsite backup

`scripts/backup.sh` backs up configs (not media) to Cloudflare R2 with restic: `.env`, `media-stack/` (minus caches, logs, app `Backups`, `MediaCover`, the Tunarr search index, Jellyfin metadata), Pi-hole `pihole.toml`, `gravity.db` and `etc-dnsmasq.d`, Vaultwarden data, the daily Vaultwarden snapshots, Open WebUI data, and RomM saves, config and a MariaDB dump (taken live, RomM keeps running). It briefly stops the apps with live SQLite databases (Pi-hole keeps running), keeps 7 daily, 4 weekly and 6 monthly snapshots, and creates the repository on first run.

1. Fill in the `R2_*` and `RESTIC_*` variables in `.env`. Keep `RESTIC_PASSWORD` somewhere off this machine; without it nothing can be restored.
2. Run it once by hand: `./scripts/backup.sh`.
3. Schedule it, for example `30 4 * * * cd ~/docker && ./scripts/backup.sh 2>&1 | logger -t homelab-backup` in `crontab -e`.

Restore: `docker run --rm -it -e RESTIC_REPOSITORY -e RESTIC_PASSWORD -e AWS_ACCESS_KEY_ID=<key> -e AWS_SECRET_ACCESS_KEY=<secret> -e AWS_DEFAULT_REGION=auto -v /tmp/restore:/restore restic/restic:0.18.0 restore latest --target /restore`.

## Verifying the VPN

Gluetun adds an iptables kill switch: its `OUTPUT` policy is `DROP`, and it only allows the Docker and LAN subnets (`FIREWALL_OUTBOUND_SUBNETS`), the Mullvad endpoint, and `tun0`. Containers using `network_mode: service:gluetun` share that namespace, so if the tunnel drops their traffic is blocked, not sent out over the normal connection.

To check it from the Docker host:

```sh
curl -s https://am.i.mullvad.net/ip                                  # host's real IP
docker exec qbittorrent wget -qO- https://am.i.mullvad.net/json      # should show mullvad_exit_ip: true
docker exec gluetun iptables -S OUTPUT                               # policy DROP, no rule for eth0 to the internet
docker logs gluetun 2>&1 | grep -E 'Public IP|leak check'
```

The two IPs must differ. DNS inside the namespace goes through gluetun's own resolver, and its upstream queries leave through the tunnel.

## Notes

- Caddy serves every `*.rackcellar.com` host with one wildcard Let's Encrypt cert (DNS-01 via Cloudflare); no client CA setup is needed. Unknown hosts are dropped.
- Jellyfin reserves an Nvidia GPU; remove its `deploy` block on a host without one.
- Image versions are pinned in `docker-compose.yml` and bumped by Renovate pull requests (`renovate.json`). Gluetun is pinned by digest because the deployed build is newer than the latest release tag.
