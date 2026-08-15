# Security notes

## What runs as what

| Process | User |
| --- | --- |
| Entrypoint, first phase | root — only to remap the runtime uid/gid and align ownership |
| Everything after that: SteamCMD, Proton, the game, backups | `PUID:PGID`, default `1000:1000` |

The step-down uses `setpriv --reuid --regid --init-groups --inh-caps=-all
--no-new-privs`, so the server process has no inheritable capabilities and cannot
regain privileges through a setuid binary. `setpriv` comes from `util-linux` in the
base image; no `gosu`-style helper binary is added.

To skip the root phase entirely, run the container as a non-root user:

```yaml
services:
  astroneer:
    user: "1000:1000"
    cap_drop: [ALL]        # no cap_add needed in this mode
    security_opt: [no-new-privileges:true]
```

The volumes must already be owned by that uid, because nothing can chown them
afterwards. `ASTRO_ALLOW_ROOT=true` exists for debugging and should never be used
in a deployment.

## Capabilities

The shipped `docker-compose.yml` drops everything and adds back only what the
first phase needs:

| Capability | Needed for |
| --- | --- |
| `CHOWN` | fixing ownership of bind-mounted data |
| `DAC_OVERRIDE` | creating directories inside a volume owned by another uid |
| `FOWNER` | adjusting modes on those directories |
| `SETUID`, `SETGID` | the `setpriv` step-down |

Proton and the game need none of these. In the `user:` mode above, drop all five.
`SYS_PTRACE` is *not* required — do not add it unless a specific failure proves
otherwise.

## Attack surface

- **Published ports.** Only UDP `ASTRO_PORT`. Nothing else needs to be reachable.
- **The console is not published.** `ConsolePort` is a cleartext TCP protocol whose
  first line is the password; it stays on the container network and is reached
  with `docker compose exec`. Never add it to `ports:`.
- **Passwords on disk.** The game writes `ServerPassword` and `ConsolePassword`
  into `AstroServerSettings.ini` in cleartext. That file lives in the data volume;
  treat the volume as secret material. `*_FILE` indirection keeps secrets out of
  `.env` and `docker inspect`, but cannot change what the game writes.
- **Outbound HTTPS.** Used for the public-IP lookup (`ASTRO_PUBLIC_IP=auto`) and
  by SteamCMD. Pin `ASTRO_PUBLIC_IP` to a literal address to remove the first one.
- **Third-party code.** Proton and the game come from upstream releases: the Proton
  tarball is verified against its published `sha512sum`, and game content is
  verified by Steam's own depot checks (`app_update ... validate`). SteamCMD itself
  is a rolling download with no upstream checksum; pass `STEAMCMD_SHA256` at build
  time to pin it.
- **Anonymous Steam login only.** No Steam credentials are ever needed or read; the
  dedicated server is a free anonymous app.

## Things deliberately not done

- **`read_only: true`.** Proton needs a writable Wine prefix, SteamCMD needs a
  writable install tree, and the game writes saves and logs. Those are all volumes,
  but Wine also writes into `/tmp`, so a read-only root filesystem only works with
  `tmpfs` mounts. `/tmp` is already a `tmpfs` in the shipped compose file; enabling
  `read_only` on top of that is plausible but not verified here.
- **`seccomp=unconfined`.** Not required. Do not relax seccomp on a hunch.
- **Steam Linux Runtime / pressure-vessel.** Proton builds are made for it, but
  nesting pressure-vessel inside Docker needs user namespaces and `bwrap`
  privileges. This image runs `proton run` directly against the host libraries
  instead, which is the approach every working Astroneer container uses.

## Reporting

Open a GitHub issue for anything security-relevant in this image. Vulnerabilities
in the game itself belong to System Era Softworks, and Proton issues to the
respective Proton project.
