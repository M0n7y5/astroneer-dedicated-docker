# Operations

## Day to day

```bash
docker compose up -d
docker compose logs -f                                  # entrypoint + game log
docker compose ps                                       # health column
docker compose restart astroneer                        # apply .env changes
docker compose down                                     # save, then stop
```

`docker compose down` triggers the shutdown sequence: `DSSaveGame`,
`DSServerShutdown`, then a bounded wait, then signals. Keep
`stop_grace_period` (compose) above `ASTRO_STOP_TIMEOUT` (env) or Docker will
`SIGKILL` the container mid-save; exit code 137 in the logs means exactly that.

## Console

```bash
docker compose exec astroneer astro-rcon DSListPlayers
docker compose exec astroneer astro-rcon DSServerStatistics
docker compose exec astroneer astro-rcon DSSaveGame
docker compose exec astroneer astro-rcon DSListGames
docker compose exec astroneer astro-rcon 'DSSetPlayerCategoryForPlayerName "Someone" Admin'
docker compose exec astroneer astro-rcon DSKickPlayerGuid 76561198000000000
```

Replies are JSON. The password is read from `AstroServerSettings.ini` when
`ASTRO_RCON_PASSWORD` is not in the environment, so `exec` works without extra
arguments.

## Is it actually reachable?

`astro-check` asks an external checker two independent questions and explains the
answer:

```console
$ docker compose exec astroneer astro-check
  address              203.0.113.10:8777
  registered (playfab) true
  reachable (network)  false
  version              1.43.2.0 (latest 1.43.2.0, up to date: true)
  players              0 / 6
  uptime               1585s
```

- `registered` false → the server's own configuration was rejected, almost always
  `PublicIP`. Give it two or three minutes after startup before believing this.
- `reachable` false → the configuration is fine and the server is registered, but
  the game port is not open from the internet: forward **UDP** `ASTRO_PORT` to the
  Docker host, with the same port number on both sides of the container.

Exit status is non-zero when either check fails, so it works in a monitoring
script. It only needs outbound HTTPS; override the endpoint with
`ASTRO_CHECK_ENDPOINT`.

## Backups

Container-side backups run every `ASTRO_BACKUP_INTERVAL` minutes: the server is
asked to save, then new `*.savegame` files are copied to `/backups`, keeping
`ASTRO_BACKUP_KEEP` per save name. A backup also runs during shutdown.

```bash
docker compose exec astroneer astro-backup create      # save + copy now
docker compose exec astroneer astro-backup prune       # apply retention now
docker compose exec astroneer ls -la /backups
```

Save file names are `<Name>$<YYYY.MM.DD-HH.MM.SS>.savegame`, so the name is
already unique and lexical order is chronological.

To keep backups on the host instead of in a volume, replace the volume with a
bind mount and make sure it is writable by `PUID:PGID`:

```yaml
volumes:
  - ./backups:/backups
```

```bash
mkdir -p backups && sudo chown 1000:1000 backups
```

## Restoring or importing a world

`/backups/restore` is an import drop-box, processed on every start.

```bash
docker compose cp ./MYWORLD\$2026.01.01-12.00.00.savegame \
  astroneer:/backups/restore/
docker compose down
# ASTRO_SAVE_NAME must be the part left of the '$'
sed -i 's/^#\?ASTRO_SAVE_NAME=.*/ASTRO_SAVE_NAME=MYWORLD/' .env
docker compose up -d
```

Files already present in the save directory are skipped rather than overwritten.
Rolling back to a backup is the same flow with a file from `/backups`.

## Updates

Game updates land through SteamCMD on container start
(`ASTRO_UPDATE_ON_START=true`), so a restart is an update:

```bash
docker compose restart astroneer
```

To have the container notice a new build by itself, set
`ASTRO_UPDATE_CHECK_INTERVAL=3600`. On a version change it performs the normal
graceful shutdown; the compose restart policy brings it back and the update is
applied on boot. Players are not warned, so pick a quiet interval or drive
restarts from outside.

Image updates:

```bash
docker compose pull && docker compose up -d
```

Bumping GE-Proton is a build-arg change (`GE_PROTON_VERSION`) — the Wine prefix in
`/data/compat/728470/pfx` is upgraded by Proton on next start. If a Proton bump
misbehaves, stop the container, delete that prefix directory, and start again; it
is rebuilt from scratch and contains no game state.

## Health

```bash
docker inspect --format '{{.State.Health.Status}}' astroneer
docker inspect --format '{{json .State.Health.Log}}' astroneer | jq
```

The probe asks the game console for `DSServerStatistics`. `starting` for the
first few minutes is expected: the initial SteamCMD download and Wine prefix
creation are covered by a 15 minute `start-period`. Without a console
(`ASTRO_RCON_ENABLED=false`) it degrades to a process check.

## Troubleshooting

**Players cannot see or join the server.**
Check the advertised address and port, which are logged on start:

```bash
docker compose logs astroneer | grep -E 'server address|PublicIP'
docker compose exec astroneer grep -E 'PublicIP|Port' \
  /data/server/Astro/Saved/Config/WindowsServer/AstroServerSettings.ini
```

`PublicIP` must be your routable IPv4 address, UDP `ASTRO_PORT` must be forwarded,
and the published host port must equal `ASTRO_PORT`. Registration with the backend
takes two to three minutes after start.

**The server exits by itself about ten seconds after starting, with status 0.**
`PublicIP` is not a routable address. Measured against build 1.43.2.0: given
`127.0.0.1` or an RFC1918 address the server starts, decides it cannot advertise
itself, and quits cleanly. There is no "LAN-only" mode — a private `PublicIP`
does not work, so this image refuses the configuration up front unless
`ASTRO_ALLOW_PRIVATE_IP=true` is set. Use your WAN address.

**You are on the same machine or LAN as the server and cannot join.**
Your router almost certainly does not hairpin, so traffic to your own public
address never comes back. Check it, with the container running:

```bash
# 0 delivered for the public address means no hairpinning
docker compose exec astroneer awk '/^Udp:/ && $2 ~ /^[0-9]+$/ {print $2}' /proc/net/snmp
timeout 2 bash -c 'exec 3<>/dev/udp/<your.wan.ip>/8777 && printf probe >&3'
docker compose exec astroneer awk '/^Udp:/ && $2 ~ /^[0-9]+$/ {print $2}' /proc/net/snmp
```

Two ways out, in order of preference:

1. Type the server's **LAN** address in the game's dedicated-server list
   (`192.168.x.y:8777`). The server listens on `0.0.0.0`, so the packets arrive;
   only the address the server *advertises* has to be public.
2. Redirect the public address locally, which keeps the dialled address and
   `PublicIP` identical. On the Docker host:

   ```bash
   # DNAT to the host's LAN address, not 127.0.0.1: redirecting locally
   # generated traffic to loopback also needs net.ipv4.conf.all.route_localnet=1.
   sudo iptables -t nat -A OUTPUT -p udp -d <your.wan.ip> --dport 8777 \
     -j DNAT --to-destination <your.lan.ip>:8777
   # undo with -D instead of -A
   ```

   Conntrack rewrites the replies back, so the client still sees them coming from
   the public address. Verified by watching the container's UDP counter go from
   0/3 to 3/3 delivered datagrams with the rule in place.

Players outside your network are unaffected by any of this; they need only
UDP `ASTRO_PORT` forwarded to the Docker host.

**Client connects then immediately drops.**
Encryption mismatch. Leave `ASTRO_ENCRYPTION=true`; if you must disable it, every
client needs `net.AllowEncryption=False` in its own `Engine.ini`.

**Permission denied on `/data` or `/backups`.**
The bind mount is owned by a different uid. Set `PUID`/`PGID` to match the host
directory, or `chown` it. `ASTRO_CHOWN=always` forces a recursive fixup on start.

**SteamCMD fails or the install loops.**
Stale Steam metadata is the usual cause. Back up saves first, then reset the
install while keeping the rest:

```bash
docker compose down
docker compose run --rm --entrypoint bash astroneer -c 'rm -rf /data/server /data/steam'
docker compose up -d
```

**The server will not start under Proton.**
Turn on verbose logs and read them:

```bash
ASTRO_PROTON_LOG=true docker compose up -d
docker compose exec astroneer ls -la /data/logs
```

Pinning a different `GE_PROTON_VERSION` and rebuilding is the usual fix.

**Inspecting state directly.**

```bash
docker compose exec astroneer ls -la /data/server/Astro/Saved/SaveGames
docker compose exec astroneer cat /data/server/Astro/Saved/Config/WindowsServer/Engine.ini
docker compose exec astroneer astro-update local-buildid
docker compose exec astroneer astro-update remote-buildid
```
