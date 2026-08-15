# syntax=docker/dockerfile:1
#
# Astroneer Dedicated Server — hardened container image.
#
# The Astroneer dedicated server ships as a Windows-only binary (Steam AppID
# 728470), so it is executed through a Proton build. Everything is pinned by
# build arg and verified against the checksums upstream publishes.

ARG BASE_IMAGE=debian:trixie-slim

# ---------------------------------------------------------------------------
# Stage 1: fetch and verify third-party artefacts.
# Keeps ~1.5 GB of tarballs and the download tooling out of the final image.
# ---------------------------------------------------------------------------
FROM ${BASE_IMAGE} AS fetch

SHELL ["/bin/bash", "-eo", "pipefail", "-c"]

# Proton provider. `ge` is GloriousEggroll/proton-ge-custom, `cachyos` is
# CachyOS/proton-cachyos; PROTON_ARCH picks the asset variant (cachyos also
# publishes x86_64_v3, which needs an x86-64-v3 host CPU).
ARG PROTON_FLAVOUR=ge
# renovate: datasource=github-releases depName=GloriousEggroll/proton-ge-custom
ARG PROTON_VERSION=GE-Proton10-34
ARG PROTON_ARCH=x86_64
# SteamCMD is a rolling artefact with no upstream checksum; pass STEAMCMD_SHA256
# to pin a specific download.
ARG STEAMCMD_URL=https://steamcdn-a.akamaihd.net/client/installer/steamcmd_linux.tar.gz
ARG STEAMCMD_SHA256=

# xz-utils is needed for the cachyos tarballs, which are .tar.xz.
# hadolint ignore=DL3008
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl xz-utils \
 && rm -rf /var/lib/apt/lists/*

COPY scripts/fetch-proton.sh /usr/local/bin/fetch-proton.sh

RUN /usr/local/bin/fetch-proton.sh "${PROTON_FLAVOUR}" "${PROTON_VERSION}" "${PROTON_ARCH}" /opt/proton

RUN mkdir -p /opt/steamcmd \
 && curl -fsSL -o /tmp/steamcmd.tar.gz "${STEAMCMD_URL}" \
 && if [ -n "${STEAMCMD_SHA256}" ]; then \
      echo "${STEAMCMD_SHA256}  /tmp/steamcmd.tar.gz" | sha256sum -c -; \
    fi \
 && tar -xzf /tmp/steamcmd.tar.gz -C /opt/steamcmd \
 && rm -f /tmp/steamcmd.tar.gz \
 && test -x /opt/steamcmd/steamcmd.sh

# The upstream tarballs carry the packager's uid and, for SteamCMD, a mode that
# is not executable for "other" — which is exactly what the unprivileged runtime
# user is. Normalise both trees to root-owned and world-readable.
RUN chown -R root:root /opt/proton /opt/steamcmd \
 && chmod -R a+rX /opt/proton /opt/steamcmd \
 && chmod 0755 /opt/steamcmd/steamcmd.sh /opt/proton/proton

# ---------------------------------------------------------------------------
# Stage 2: runtime.
# ---------------------------------------------------------------------------
FROM ${BASE_IMAGE} AS runtime

SHELL ["/bin/bash", "-eo", "pipefail", "-c"]

# Re-declared: a global ARG is not in scope inside a stage.
ARG BASE_IMAGE
ARG ASTRO_UID=1000
ARG ASTRO_GID=1000
ARG PROTON_FLAVOUR=ge
ARG PROTON_VERSION=GE-Proton10-34

# Build metadata, injected by CI (docker/metadata-action).
ARG BUILD_DATE
ARG VCS_REF
ARG VERSION=dev

LABEL org.opencontainers.image.title="Astroneer Dedicated Server" \
      org.opencontainers.image.description="Hardened, configurable Astroneer dedicated server running under Proton" \
      org.opencontainers.image.source="https://github.com/M0n7y5/astroneer-dedicated-docker" \
      org.opencontainers.image.documentation="https://github.com/M0n7y5/astroneer-dedicated-docker#readme" \
      org.opencontainers.image.licenses="MIT" \
      org.opencontainers.image.base.name="docker.io/library/${BASE_IMAGE}" \
      org.opencontainers.image.created="${BUILD_DATE}" \
      org.opencontainers.image.revision="${VCS_REF}" \
      org.opencontainers.image.version="${VERSION}"

# python3   : the `proton` launcher is a Python 3 script (full stdlib needed:
#             json, ctypes, csv, uuid, resource).
# lib32gcc-s1, libstdc++6: SteamCMD is a 32-bit binary, and Proton's bundled
#             Wine links against the host C++ runtime.
# libvulkan1: Proton 11 dlopens libvulkan.so.1 while importing its own helpers,
#             before it ever looks at the game. Only the loader is needed; a
#             headless server never renders anything.
# libgnutls30: Wine's TLS backend. The game talks HTTPS to the Astroneer
#             backend, so without it the server cannot register.
# libfreetype6, libfontconfig1: Wine refuses to build a prefix quietly without
#             them and logs a wall of font warnings.
# libx11-6, libxrandr2: linked by Wine's graphics driver; resolved even when no
#             display is ever opened.
# Audio, printing and Kerberos libraries are deliberately left out: a headless
# dedicated server never uses them, and each one is extra attack surface.
# tini      : PID 1 that reaps zombies. Deliberately used *without* -g so that
#             SIGTERM reaches the entrypoint only and the graceful console
#             shutdown path can run.
# passwd    : usermod/groupmod for the PUID/PGID remap.
# hadolint ignore=DL3008
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates \
      curl \
      lib32gcc-s1 \
      libstdc++6 \
      libdbus-1-3 \
      libfontconfig1 \
      libfreetype6 \
      libgnutls30 \
      libvulkan1 \
      libx11-6 \
      libxrandr2 \
      passwd \
      python3 \
      tini \
      tzdata \
 && rm -rf /var/lib/apt/lists/*

RUN groupadd --gid "${ASTRO_GID}" astroneer \
 && useradd --uid "${ASTRO_UID}" --gid "${ASTRO_GID}" --no-user-group \
      --home-dir /data/home --shell /usr/sbin/nologin astroneer \
 && mkdir -p /data /backups \
 && chown "${ASTRO_UID}:${ASTRO_GID}" /data /backups

COPY --from=fetch /opt/proton /opt/proton
COPY --from=fetch /opt/steamcmd /opt/steamcmd
COPY rootfs/ /

RUN chmod 0755 /usr/local/bin/astro-* \
 && chmod 0644 /usr/local/lib/astroneer/lib.sh /usr/local/lib/astroneer/ini-merge.awk \
 && bash -n /usr/local/bin/astro-entrypoint

ENV ASTRO_APP_ID=728470 \
    ASTRO_PROTON_DIR=/opt/proton \
    ASTRO_STEAMCMD_DIR=/opt/steamcmd \
    ASTRO_DATA_DIR=/data \
    ASTRO_BACKUP_DIR=/backups \
    ASTRO_PROTON_FLAVOUR=${PROTON_FLAVOUR} \
    ASTRO_PROTON_VERSION=${PROTON_VERSION} \
    HOME=/data/home \
    LANG=C.UTF-8 \
    PATH=/usr/local/bin:/usr/local/sbin:/usr/bin:/usr/sbin:/bin:/sbin

# Proton refuses to start without these and derives the Wine prefix from
# STEAM_COMPAT_DATA_PATH ($STEAM_COMPAT_DATA_PATH/pfx).
ENV STEAM_COMPAT_CLIENT_INSTALL_PATH=/data/steam \
    STEAM_COMPAT_DATA_PATH=/data/compat/728470 \
    PROTON_LOG_DIR=/data/logs

VOLUME ["/data", "/backups"]

# Game traffic is UDP only. The RCON console (ConsolePort) is intentionally not
# exposed; keep it on the container network.
EXPOSE 8777/udp

STOPSIGNAL SIGTERM

# First boot downloads ~1.5 GB through SteamCMD and builds a Wine prefix, hence
# the long start period.
HEALTHCHECK --interval=30s --timeout=10s --start-period=15m --retries=4 \
  CMD ["/usr/local/bin/astro-healthcheck"]

WORKDIR /data

ENTRYPOINT ["/usr/local/bin/astro-entrypoint"]
