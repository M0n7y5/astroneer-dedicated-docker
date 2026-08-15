# astroneer-dedicated-docker

Astroneer dedicated server in a container, built for `docker compose`.

The official server is a Windows-only binary (Steam AppID `728470`), so it runs
under [GE-Proton](https://github.com/GloriousEggroll/proton-ge-custom). This image
wraps that with SteamCMD-based installs and updates, environment-driven `.ini`
generation, save backups, a save-flushing graceful shutdown, and a health check
that talks to the game's own console.

```bash
git clone https://github.com/M0n7y5/astroneer-dedicated-docker
cd astroneer-dedicated-docker
cp .env.example .env
$EDITOR .env          # ASTRO_OWNER_NAME is the only value you must set
docker compose up -d
docker compose logs -f
```

First start downloads ~1.5 GB through SteamCMD and builds a Wine prefix, which
takes several minutes. Then connect from the game's *Dedicated Servers* tab using
`<public-ip>:8777`.

## docker compose

The [`docker-compose.yml`](docker-compose.yml) in this repository is ready to use
and reads `.env`. If you would rather not clone anything, this is a complete,
self-contained equivalent — the only value you must change is `ASTRO_OWNER_NAME`:

```yaml
name: astroneer

services:
  astroneer:
    image: ghcr.io/m0n7y5/astroneer-dedicated-docker:latest
    container_name: astroneer
    restart: unless-stopped

    # The world is written on autosave and on a clean shutdown. The 10s default
    # is not enough: the container gets SIGKILLed mid-save and you lose progress.
    stop_grace_period: 3m

    environment:
      # --- required ---
      ASTRO_OWNER_NAME: "YourSteamName"   # exact Steam display name of the admin

      # --- almost always set ---
      ASTRO_SERVER_NAME: "My Astroneer Server"
      ASTRO_SERVER_PASSWORD: "change-me"
      ASTRO_PORT: "8777"
      ASTRO_PUBLIC_IP: "auto"             # must end up as a routable WAN address

      # --- host integration ---
      PUID: "1000"                        # owns /data and /backups
      PGID: "1000"
      TZ: "UTC"

    ports:
      # UDP only, and the host port must equal ASTRO_PORT.
      - "8777:8777/udp"

    volumes:
      - astroneer-data:/data              # game install, Wine prefix, config
      - astroneer-backups:/backups        # save backups + the restore drop-box

    # The entrypoint is root only long enough to align volume ownership and drop
    # to PUID:PGID; the game never runs as root. These are the only capabilities
    # that step-down needs.
    cap_drop: [ALL]
    cap_add: [CHOWN, DAC_OVERRIDE, FOWNER, SETUID, SETGID]
    security_opt: [no-new-privileges:true]

    tmpfs:
      - /tmp:mode=1777,size=256m          # Wine needs a writable /tmp

    logging:
      driver: json-file
      options: { max-size: "10m", max-file: "5" }

volumes:
  astroneer-data:
  astroneer-backups:
```

To keep saves and backups on the host instead of in named volumes, swap the
mounts and make the directories writable by `PUID:PGID` first:

```yaml
    volumes:
      - ./data:/data
      - ./backups:/backups
```

```bash
mkdir -p data backups && sudo chown 1000:1000 data backups
```

Running fully rootless is supported too — see
[`docs/SECURITY.md`](docs/SECURITY.md) for the `user:` variant, which needs no
added capabilities at all.

## Common settings

The ones people actually change. Every variable, including the ~20 not listed
here, is in [`docs/CONFIGURATION.md`](docs/CONFIGURATION.md).

| Variable | Default | What it does |
| --- | --- | --- |
| `ASTRO_OWNER_NAME` | — | **Required.** Steam display name that becomes server admin. Matched exactly on join |
| `ASTRO_SERVER_NAME` | `Astroneer Dedicated Server` | Name shown in the in-game server list |
| `ASTRO_SERVER_PASSWORD` | empty | Join password. Empty means anyone with the address can join |
| `ASTRO_PORT` | `8777` | Game port, UDP. Publish the *same* number on the host |
| `ASTRO_PUBLIC_IP` | `auto` | Advertised address. `auto` detects your WAN IP over HTTPS. Must be routable — a private address makes the server quit |
| `ASTRO_MAX_PLAYERS` | `8` | Player cap; 8 is the engine limit |
| `ASTRO_SAVE_NAME` | server default | Which world to load: the part of the save file name left of the `$` |
| `ASTRO_AUTOSAVE_INTERVAL` | `900` | Seconds between in-game autosaves |
| `ASTRO_MAX_FPS` / `ASTRO_MAX_IDLE_FPS` | `30` / `3` | Tick rate with players connected / while empty |
| `ASTRO_DENY_UNLISTED` | `false` | Allow-list-only mode; the list is managed in game |
| `ASTRO_ENCRYPTION` | `true` | Leave on unless every client also disables it |
| `PUID` / `PGID` | `1000` | uid/gid that owns the data and runs the server |
| `TZ` | `UTC` | Container time zone |
| `ASTRO_BACKUP_INTERVAL` | `30` | Minutes between save backups; `0` disables |
| `ASTRO_BACKUP_KEEP` | `24` | Backups kept per save name |
| `ASTRO_UPDATE_ON_START` | `true` | Run SteamCMD on every start, so a restart is an update |
| `ASTRO_STOP_TIMEOUT` | `120` | Seconds to wait for the world to be written on shutdown |
| `ASTRO_RCON_PASSWORD` | generated | Console password; generated once and kept in `AstroServerSettings.ini` |

Unset variables are left alone rather than defaulted, so anything you edit by
hand in the server's own `.ini` files survives a restart.

Any variable can be read from a file by appending `_FILE`
(`ASTRO_SERVER_PASSWORD_FILE=/run/secrets/astro_password`), which keeps secrets
out of `docker inspect`.

## Design

| Concern | Choice | Why |
| --- | --- | --- |
| Wine layer | GE-Proton 10.34, pinned by `PROTON_VERSION`, sha512-verified | Plain Wine cannot do the Diffie-Hellman handshake Astroneer needs. GE-Proton **11.x does not work**: the server starts and stalls in early init, so the 10.x line is pinned |
| Privileges | root entrypoint drops to `PUID:PGID` via `setpriv --no-new-privs --inh-caps=-all` | Bind-mount ownership works, and the game itself never runs as root |
| Capabilities | `cap_drop: ALL` plus the five caps the step-down needs | Nothing else is required, including for Proton |
| Config | Per-key merge into the server's own `.ini` files | Unset variables and hand edits survive restarts |
| Shutdown | `DSSaveGame` + `DSServerShutdown` over the console, then escalation | Astroneer only persists the world on autosave or clean exit |
| Health | `DSServerStatistics` over the console | UDP cannot be probed usefully; a live console proves the server is serving |
| Runtime deps | `bash`, `python3` (Proton needs it), `tini`, SteamCMD's 32-bit libs | No Node.js, no supervisor, no X server |

Layout inside the container:

```
/opt/proton                 GE-Proton (image layer, read-only)
/opt/steamcmd               SteamCMD  (image layer, read-only)
/data/server                game install; Astro/Saved/{Config,SaveGames,Logs}
/data/compat/728470/pfx     Wine prefix
/data/config                optional .ini overlays you provide
/data/logs                  Proton logs
/data/home                  HOME for SteamCMD and Proton
/backups                    save-game backups; /backups/restore is the import drop-box
```

### Verified behaviour

Everything below was measured against Astroneer dedicated server build `1.43.2.0`
in this image, not inferred:

- **GE-Proton 10-34 works, 11-5 does not.** Under 11-5 the process starts, creates
  `Astro/Saved/Logs`, and then sits idle single-threaded without ever binding its
  ports. 10-34 reaches 30 threads, binds UDP `ASTRO_PORT` and TCP `ConsolePort`,
  and answers the console.
- **`PublicIP` must be routable.** With `127.0.0.1` or an RFC1918 address the
  server exits by itself with status 0 after ~10 seconds. There is no LAN-only
  mode, so a non-routable address is a startup error here.
- **The game writes no logs.** With `-log` confirmed in the process arguments,
  neither the shipping binary nor the `AstroServer.exe` wrapper produces a log
  file or stdout output. Use the console for status.
- **Shutdown persists the world.** `docker stop` exits 0 in ~12 s after
  `DSSaveGame` + `DSServerShutdown`, and a fresh `.savegame` appears.
- **The console reflects the configuration.** `DSServerStatistics` returns the
  configured `maxInGamePlayers`, `saveGameName`, `ownerName`, `serverURL` and
  `hasServerPassword`.

## Configuration

Everything is environment-driven; see [`.env.example`](.env.example) for the
common knobs and [`docs/CONFIGURATION.md`](docs/CONFIGURATION.md) for the full
reference, including:

- every named `ASTRO_*` variable and the `.ini` key it maps to,
- `ASTROSETTING_<Key>` / `ENGINESETTING_<Section>__<Key>` passthrough for keys
  without a named variable,
- `.ini` overlay files for anything else,
- `*_FILE` secret indirection for passwords.

`ASTRO_PUBLIC_IP` matters more than it looks: the server registers that address
with the Astroneer backend, and clients dial it directly. `auto` (the default)
detects it over HTTPS. Forward **UDP** `ASTRO_PORT` on the router, and keep the
host and container port numbers identical.

## Joining from the machine that runs it

Most routers do not hairpin, so traffic from inside your network to your own
public address never arrives — and the public address is the only thing Astroneer
will advertise. Check whether yours does:

```bash
docker compose exec astroneer awk '/^Udp:/ && $2 ~ /^[0-9]+$/ {print $2}' /proc/net/snmp
timeout 2 bash -c 'exec 3<>/dev/udp/<your.wan.ip>/8777 && printf probe >&3'
docker compose exec astroneer awk '/^Udp:/ && $2 ~ /^[0-9]+$/ {print $2}' /proc/net/snmp
```

If the counter does not move, add the server's **LAN** address in the game's
dedicated-server list instead — the server listens on `0.0.0.0`, only the
advertised address must be public. `docs/OPERATIONS.md` also has a local DNAT
rule that makes the public address work from the host.

## Operating it

```bash
docker compose logs -f                                    # server console output
docker compose exec astroneer astro-check                 # is it registered and reachable?
docker compose exec astroneer astro-rcon DSListPlayers    # who is online
docker compose exec astroneer astro-rcon DSSaveGame       # save now
docker compose exec astroneer astro-backup create         # save + copy to /backups
docker compose restart astroneer                          # apply .env changes
docker compose down                                       # saves, then stops
```

More in [`docs/OPERATIONS.md`](docs/OPERATIONS.md): backups and restores, moving
an existing world in, updates, and troubleshooting. Hardening notes and the
threat model are in [`docs/SECURITY.md`](docs/SECURITY.md).

## Development

```bash
./tests/run-tests.sh                     # config/INI logic, no container needed
docker build -t astroneer-dedicated .
docker run --rm astroneer-dedicated astro-config --help
```

CI runs hadolint, shellcheck, these tests, a Trivy scan and a multi-stage build on
every push; tags publish to `ghcr.io/m0n7y5/astroneer-dedicated-docker`.

## Prior art and how this differs

The container/automation landscape as of August 2026:

| Project | State | Runtime | Notes |
| --- | --- | --- | --- |
| [barumel/docker-astroneer-server](https://github.com/barumel/docker-astroneer-server) | maintained | GE-Proton 10-27 | Node.js layer for config, backups, corrupt-save restore. Fixed `steam` user |
| [birdhimself/astroneer-docker](https://github.com/birdhimself/astroneer-docker) | maintained | Wine + AstroTuxLauncher | Good operator UX; unpinned `base-wine:latest`; runs the wrapper exe |
| [deep40k/pterodactyl-astroneer](https://github.com/deep40k/pterodactyl-astroneer) | maintained | GE-Proton 10-27 | Pterodactyl-shaped, panel-managed |
| [JoeJoeTV/AstroTuxLauncher](https://github.com/JoeJoeTV/AstroTuxLauncher) | maintained | host Wine | Not a container; notifications, RCON, net self-test |
| [pelican-eggs stock egg](https://github.com/pelican-eggs/eggs/blob/master/game_eggs/steamcmd_servers/astroneer/egg-astroneer-dedicated-server.json) | broken | unpinned GE-Proton latest | [runtime failure reported](https://github.com/pterodactyl/game-eggs/issues/500) |
| [altercode/astroneer-linux](https://gitlab.com/altercode/astroneer-linux) | dead (2024) | Flatpak Proton-GE | Runs as root, forces encryption off |
| [alatnet/astroneer-docker-server](https://github.com/alatnet/astroneer-docker-server) | dead (2020) | plain Wine | README: clients cannot connect |
| LinuxGSM / Helm / Nomad / Unraid template | none exist | — | [LinuxGSM declined](https://github.com/GameServerManagers/LinuxGSM/discussions/4651) |

Credit where due: barumel established the GE-Proton + SteamCMD recipe for this
game, and the AstroLauncher/AstroTux family documented the console protocol and
the settings surface.

What this image adds that none of the containers above have:

- **Runtime-selectable `PUID`/`PGID`** with a `setpriv` step-down. Every other
  Linux image runs as root or as one baked-in uid.
- **A real `HEALTHCHECK`** that asks the game's own console whether it is serving.
- **Graceful shutdown that persists the world**: `DSSaveGame` + `DSServerShutdown`
  on SIGTERM, then bounded escalation.
- **`astro-check`**, an external reachability and registration self-test.
- **A diagnosable self-exit**: the server quits with status 0 when it rejects its
  configuration, which turns into a non-zero exit and an explanation instead of a
  silent restart loop.
- **Checksum-pinned, swappable Proton** (`ge` or `cachyos`) via build args.
- **No language runtime**: bash, awk and the Proton launcher's own Python. No
  Node.js, no supervisor, no X server.

Deliberately not implemented: Discord/ntfy notifications, a web admin UI,
scheduled restarts, arm64 (`box64`) and mod/`.pak` support (no project has the
last one). Corrupt-save auto-restore is left out because the upstream heuristic —
two `.savegame` files sharing a base name — is speculative; backups plus the
`/backups/restore` drop-box cover the same ground explicitly.

## Licence

MIT, see [LICENSE](LICENSE). Astroneer is a trademark of System Era Softworks;
this project is unaffiliated and ships no game files.
