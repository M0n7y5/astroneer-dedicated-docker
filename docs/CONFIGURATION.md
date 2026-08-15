# Configuration reference

Every setting is an environment variable. The entrypoint merges them into the
server's own configuration files on each start:

- `/data/server/Astro/Saved/Config/WindowsServer/AstroServerSettings.ini`
- `/data/server/Astro/Saved/Config/WindowsServer/Engine.ini`

## How merging works

Precedence, lowest to highest:

1. whatever the server itself wrote to disk,
2. the named `ASTRO_*` variables below,
3. `ASTROSETTING_<Key>` and `ENGINESETTING_<Section>__<Key>` passthrough,
4. `/data/config/AstroServerSettings.ini` and `/data/config/Engine.ini` overlays.

Only the keys named by 2-4 are rewritten. Anything else — comments, unknown keys,
repeated struct keys such as `PlayerProperties`, the `OwnerGuid` the server
resolved for itself — is left untouched. An **unset** variable therefore leaves the
on-disk value alone, so a hand edit sticks as long as you do not also set the
matching variable.

Set `ASTRO_MANAGE_CONFIG=false` to disable the whole mechanism and manage both
files yourself.

The server rewrites these files when it exits, so edit them only while the
container is stopped. Changes take effect on restart; nothing is hot-reloaded.

## Server identity and gameplay

| Variable | `.ini` key | Default | Notes |
| --- | --- | --- | --- |
| `ASTRO_OWNER_NAME` | `OwnerName` | — | **Required.** Steam display name of the owner. Matched exactly on join |
| `ASTRO_SERVER_NAME` | `ServerName` | `Astroneer Dedicated Server` | Name in the server list |
| `ASTRO_ADVERTISED_NAME` | `ServerAdvertisedName` | unset | Overrides the displayed name when set |
| `ASTRO_SERVER_PASSWORD` | `ServerPassword` | empty | Always written, so clearing it removes the password |
| `ASTRO_MAX_PLAYERS` | `MaximumPlayerCount` | server default (8) | 8 is the engine limit |
| `ASTRO_MAX_FPS` | `MaxServerFramerate` | server default (30) | Tick rate with players connected |
| `ASTRO_MAX_IDLE_FPS` | `MaxServerIdleFramerate` | server default (3) | Tick rate while empty |
| `ASTRO_AUTOSAVE_INTERVAL` | `AutoSaveGameInterval` | server default (900) | Seconds between autosaves |
| `ASTRO_INGAME_BACKUP_INTERVAL` | `BackupSaveGamesInterval` | server default (7200) | The game's own save rotation, separate from `/backups` |
| `ASTRO_SAVE_NAME` | `ActiveSaveFileDescriptiveName` | server default | Name left of the `$` in the save file name |
| `ASTRO_LOAD_AUTOSAVE` | `bLoadAutoSave` | server default (True) | |
| `ASTRO_DENY_UNLISTED` | `DenyUnlistedPlayers` | `False` | Allow-list-only mode; the list is managed in game |
| `ASTRO_PLAYER_TIMEOUT` | `PlayerActivityTimeout` | `0` | Idle kick in seconds, 0 disables |
| `ASTRO_VERBOSE_PLAYERS` | `VerbosePlayerProperties` | server default | Verbose per-player logging |
| `ASTRO_DISABLE_SERVER_TRAVEL` | `bDisableServerTravel` | server default | Blocks interplanetary travel |
| `ASTRO_WAIT_FOR_PLAYERS` | `bWaitForPlayersBeforeShutdown` | server default | |
| `ASTRO_HEARTBEAT_INTERVAL` | `HeartbeatInterval` | server default | |
| `ASTRO_ENABLE_AUTO_RESTART` | `EnableAutoRestart` | `False` | Restarts belong to Docker, not the game |

`OwnerGuid` is set to `0` on a fresh server so the first matching player claims
ownership; once the server has written a real GUID it is never overwritten.

## Networking

| Variable | Effect | Default |
| --- | --- | --- |
| `ASTRO_PORT` | `Engine.ini [URL] Port` and `AstroServerSettings Port` | `8777` |
| `ASTRO_PUBLIC_IP` | `PublicIP`. `auto` looks it up over HTTPS | `auto` |
| `ASTRO_PUBLIC_DOMAIN` | Resolve this host's A record and use it as `PublicIP` | unset |
| `ASTRO_PUBLIC_IP_PROVIDERS` | Space-separated lookup URLs, tried in order | ipify, icanhazip, ifconfig.me |
| `ASTRO_ALLOW_PRIVATE_IP` | Accept a non-routable `PublicIP` instead of refusing to start | `false` |
| `ASTRO_ENCRYPTION` | `Engine.ini [SystemSettings] net.AllowEncryption` | `true` |
| `ASTRO_MAX_CLIENT_RATE` | `IpNetDriver MaxClientRate` | unset |
| `ASTRO_MAX_INTERNET_CLIENT_RATE` | `IpNetDriver MaxInternetClientRate` | unset |

Rules that come from the game, not this image:

- Game traffic is **UDP only** on `ASTRO_PORT`. Forward that one port.
- The published host port must equal `ASTRO_PORT`. The server advertises its own
  port to the backend, so `12345:8777` makes it unreachable — set
  `ASTRO_PORT=12345` and publish `12345:12345`.
- `PublicIP` **must** be a routable IPv4 address. Measured against build
  1.43.2.0: with a loopback or RFC1918 address the server starts and then exits
  on its own with status 0 after roughly ten seconds. This image therefore treats
  a non-routable address as a fatal configuration error; `ASTRO_ALLOW_PRIVATE_IP=true`
  downgrades it to a warning if you want to see it fail for yourself.
- Clients dial `IP:PORT`. A hostname cannot be used to join, which is why
  `ASTRO_PUBLIC_DOMAIN` only resolves the address.
- Players on the same LAN — including on the Docker host itself — usually cannot
  reach the public address, because most routers do not hairpin. They can dial
  the server's LAN address instead: the server listens on `0.0.0.0`, and only the
  advertised address has to be public. See `docs/OPERATIONS.md` for a way to
  verify this and for a local redirect that keeps both addresses identical.
- `ASTRO_ENCRYPTION=false` requires **every** client to set
  `net.AllowEncryption=False` in its own `Engine.ini`. Leave it on unless you
  know otherwise.

## Console (RCON)

| Variable | Effect | Default |
| --- | --- | --- |
| `ASTRO_RCON_ENABLED` | Write `ConsolePort`/`ConsolePassword` and use the console | `true` |
| `ASTRO_RCON_PORT` | `ConsolePort` | `1234` |
| `ASTRO_RCON_PASSWORD` | `ConsolePassword`; generated once when empty | generated |
| `ASTRO_RCON_TIMEOUT` | Seconds to wait for a reply | `5` |

The console is a plain TCP socket with a cleartext password: **never publish it.**
It is not in `ports:` for that reason. Reach it from inside the container:

```bash
docker compose exec astroneer astro-rcon DSListPlayers
docker compose exec astroneer astro-rcon DSServerStatistics
docker compose exec astroneer astro-rcon 'DSSetPlayerCategoryForPlayerName "Someone" Admin'
```

Commands: `DSListPlayers`, `DSListGames`, `DSServerStatistics`, `DSSaveGame`,
`DSLoadGame`, `DSNewGame`, `DSKickPlayerGuid`,
`DSSetPlayerCategoryForPlayerName`, `DSSetDenyUnlisted`, `DSServerShutdown`.

Disabling the console costs you the graceful save-on-shutdown, consistent
backups, and the deep health check; the health check falls back to a process
liveness test.

## Operations

| Variable | Effect | Default |
| --- | --- | --- |
| `PUID` / `PGID` | uid/gid that owns the data and runs the server | `1000` |
| `UMASK` | umask for created files | `0002` |
| `TZ` | Container time zone | `UTC` |
| `ASTRO_CHOWN` | `auto` chowns only when `/data` ownership does not match; `always` forces it; `never` skips it | `auto` |
| `ASTRO_ALLOW_ROOT` | Run the server as root. Do not | `false` |
| `ASTRO_UPDATE_ON_START` | Run SteamCMD on every start | `true` |
| `ASTRO_STEAM_VALIDATE` | `auto` validates on first install only; `true` always | `auto` |
| `ASTRO_UPDATE_CHECK_INTERVAL` | Poll Steam for a new build every N seconds and restart to apply it; `0` disables | `0` |
| `ASTRO_BACKUP_INTERVAL` | Minutes between save backups; `0` disables | `30` |
| `ASTRO_BACKUP_KEEP` | Backups kept per save name | `24` |
| `ASTRO_BACKUP_ON_STOP` | Back up during shutdown | `true` |
| `ASTRO_STOP_TIMEOUT` | Seconds to wait for a clean exit before signalling | `120` |
| `ASTRO_STOP_SAVE_WAIT` | Seconds between `DSSaveGame` and `DSServerShutdown` | `5` |
| `ASTRO_LOG_TAIL` | Stream the game's log files to container stdout, if it ever writes any | `false` |
| `ASTRO_PROTON_LOG` | Verbose Proton/Wine logging into `/data/logs` | `false` |
| `ASTRO_MANAGE_CONFIG` | Generate the `.ini` files at all | `true` |
| `ASTRO_SERVER_ARGS` | Extra arguments appended to the server command line | unset |
| `ASTRO_MIN_RUNTIME` | A run shorter than this that ends with status 0 is reported as a failure | `60` |
| `ASTRO_CHECK_ENDPOINT` | Checker used by `astro-check` | astroservercheck.joejoetv.de |

The retail dedicated server writes **no logs**. Verified on build 1.43.2.0: with
`-log` confirmed in the process arguments, both the shipping binary and the
`AstroServer.exe` wrapper leave `Astro/Saved/Logs` empty and print nothing to
stdout — logging is compiled out of the shipping build. `ASTRO_LOG_TAIL` is
therefore off by default and gives up after two minutes; use the console
(`astro-rcon DSServerStatistics`) to see what the server is doing.

Keep `ASTRO_STOP_TIMEOUT` below the compose `stop_grace_period`, otherwise Docker
kills the container mid-save and you lose progress (exit code 137).

## Passthrough for keys without a variable

```yaml
environment:
  # -> [/Script/Astro.AstroServerSettings] ExitSemaphore=astro
  ASTROSETTING_ExitSemaphore: astro
  # -> [SystemSettings] net.MaxConnections=16 in Engine.ini
  ENGINESETTING_SystemSettings__net.MaxConnections: "16"
```

The part before `__` is the section name, the part after it is the key. Section
names containing `/` or `.` work here, but the overlay files below are easier to
read for those.

## Overlay files

Anything dropped into `/data/config` is merged last and wins over the
environment:

```ini
# /data/config/AstroServerSettings.ini
[/Script/Astro.AstroServerSettings]
ServerName=Set by hand
CustomKey=whatever
```

```ini
# /data/config/Engine.ini
[/Script/OnlineSubsystemUtils.IpNetDriver]
MaxClientRate=1048576
```

Useful for settings this image does not model, and for keeping a reviewable copy
of your configuration outside the game's own files.

## Secrets

Any variable can be read from a file by appending `_FILE`, which keeps passwords
out of `docker inspect` and out of `.env`:

```yaml
services:
  astroneer:
    environment:
      ASTRO_SERVER_PASSWORD_FILE: /run/secrets/astro_password
    secrets:
      - astro_password

secrets:
  astro_password:
    file: ./secrets/astro_password
```

Note that the game stores `ServerPassword` and `ConsolePassword` in
`AstroServerSettings.ini` in cleartext regardless; the indirection protects the
transport, not the file.
