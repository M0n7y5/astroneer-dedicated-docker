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
