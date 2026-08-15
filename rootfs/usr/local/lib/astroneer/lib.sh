#!/usr/bin/env bash
# Shared helpers for the astro-* scripts. Sourced, never executed.
# shellcheck shell=bash

# --- logging ---------------------------------------------------------------
#
# Everything goes to stderr on purpose. Docker captures both streams, and it
# keeps stdout clean so helpers can return data through command substitution
# without log lines leaking into the value.

astro_log() {
  printf '%s [%s] %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "${ASTRO_LOG_TAG:-astroneer}" "$*" >&2
}
astro_warn() { astro_log "WARN  $*"; }
astro_err() { astro_log "ERROR $*"; }
astro_die() {
  astro_err "$*"
  exit 1
}

# --- primitives ------------------------------------------------------------

# astro_is_true VALUE — accepts the usual shapes of truthiness.
astro_is_true() {
  case "${1,,}" in
    1 | true | yes | y | on) return 0 ;;
    *) return 1 ;;
  esac
}

# astro_default VAR DEFAULT — export VAR=DEFAULT when unset or empty.
astro_default() {
  local -n ref="$1"
  [[ -n "${ref:-}" ]] || ref="$2"
  export "${1?}"
}

# astro_load_secret_files — for every FOO_FILE in the environment, read the file
# and export FOO with its contents (trailing newlines stripped), then drop
# FOO_FILE. Lets passwords come from Docker/Compose secrets instead of `env`.
astro_load_secret_files() {
  local var base path value
  for var in $(compgen -e); do
    [[ "$var" == *_FILE && "$var" != _* ]] || continue
    base="${var%_FILE}"
    [[ -n "$base" ]] || continue
    path="${!var}"
    [[ -n "$path" ]] || continue
    [[ -r "$path" ]] || astro_die "$var points at a file that cannot be read: $path"
    value="$(<"$path")"
    export "$base=$value"
    unset "$var"
    astro_log "loaded $base from $path"
  done
}

# astro_env_prefixed PREFIX — emit every environment entry as NAME=VALUE whose
# name starts with PREFIX. Reads /proc/self/environ instead of using compgen so
# that names which are not valid shell identifiers (ENGINESETTING_/Script/...)
# are visible too. Values must not contain newlines.
astro_env_prefixed() {
  local prefix="$1" entry
  while IFS= read -r -d '' entry; do
    [[ "$entry" == "$prefix"* && "$entry" == *=* ]] || continue
    printf '%s\n' "$entry"
  done </proc/self/environ
}

# --- paths -----------------------------------------------------------------

# astro_init_paths — derive every runtime path from ASTRO_DATA_DIR so a single
# volume (or a bind mount) holds all state.
astro_init_paths() {
  astro_default ASTRO_APP_ID 728470
  astro_default ASTRO_DATA_DIR /data
  astro_default ASTRO_BACKUP_DIR /backups
  astro_default ASTRO_PROTON_DIR /opt/proton
  astro_default ASTRO_STEAMCMD_DIR /opt/steamcmd

  astro_default ASTRO_SERVER_DIR "${ASTRO_DATA_DIR}/server"
  astro_default ASTRO_STEAM_DIR "${ASTRO_DATA_DIR}/steam"
  astro_default ASTRO_LOG_DIR "${ASTRO_DATA_DIR}/logs"
  astro_default HOME "${ASTRO_DATA_DIR}/home"

  export ASTRO_INI_DIR="${ASTRO_SERVER_DIR}/Astro/Saved/Config/WindowsServer"
  export ASTRO_SAVES_DIR="${ASTRO_SERVER_DIR}/Astro/Saved/SaveGames"
  export ASTRO_GAME_LOG_DIR="${ASTRO_SERVER_DIR}/Astro/Saved/Logs"
  export ASTRO_SETTINGS_INI="${ASTRO_INI_DIR}/AstroServerSettings.ini"
  export ASTRO_ENGINE_INI="${ASTRO_INI_DIR}/Engine.ini"
  export ASTRO_SERVER_EXE="${ASTRO_SERVER_DIR}/Astro/Binaries/Win64/AstroServer-Win64-Shipping.exe"
  export ASTRO_OVERRIDE_DIR="${ASTRO_DATA_DIR}/config"
  export ASTRO_STATE_DIR="${ASTRO_DATA_DIR}/state"
  export ASTRO_RESTORE_DIR="${ASTRO_BACKUP_DIR}/restore"

  # Proton contract: the Wine prefix lives at $STEAM_COMPAT_DATA_PATH/pfx and
  # STEAM_COMPAT_CLIENT_INSTALL_PATH must exist before prefix creation.
  astro_default STEAM_COMPAT_DATA_PATH "${ASTRO_DATA_DIR}/compat/${ASTRO_APP_ID}"
  astro_default STEAM_COMPAT_CLIENT_INSTALL_PATH "${ASTRO_STEAM_DIR}"
  astro_default PROTON_LOG_DIR "${ASTRO_LOG_DIR}"
  export STEAM_COMPAT_APP_ID="${ASTRO_APP_ID}"
  export SteamAppId="${ASTRO_APP_ID}"
  export STEAM_COMPAT_INSTALL_PATH="${ASTRO_SERVER_DIR}"
}

# --- INI access ------------------------------------------------------------

ASTRO_INI_MERGE_AWK="${ASTRO_LIB_DIR:-/usr/local/lib/astroneer}/ini-merge.awk"
export ASTRO_SETTINGS_SECTION='/Script/Astro.AstroServerSettings'

# astro_ini_get FILE SECTION KEY — echo the current value, empty when absent.
astro_ini_get() {
  local file="$1" section="$2" key="$3"
  [[ -r "$file" ]] || return 0
  awk -v want="$section" -v key="$key" '
    { sub(/\r$/, "") }
    /^[[:space:]]*\[/ {
      cur = $0
      sub(/^[[:space:]]*\[/, "", cur)
      sub(/\][[:space:]]*$/, "", cur)
      next
    }
    cur == want {
      line = $0
      sub(/^[[:space:]]+/, "", line)
      idx = index(line, "=")
      if (idx == 0) next
      k = substr(line, 1, idx - 1)
      gsub(/[[:space:]]+$/, "", k)
      if (k == key) { v = substr(line, idx + 1); sub(/^[[:space:]]+/, "", v); print v; exit }
    }
  ' "$file"
}

# astro_ini_apply FILE < patch — patch is "section<TAB>key<TAB>value" lines.
# Existing unrelated keys, comments and ordering survive; duplicate scalar keys
# collapse onto the first occurrence.
astro_ini_apply() {
  local file="$1" patch tmp
  patch="$(mktemp)"
  tmp="$(mktemp)"
  cat >"$patch"
  [[ -f "$file" ]] || : >"$file"
  if awk -f "$ASTRO_INI_MERGE_AWK" "$patch" "$file" >"$tmp"; then
    cat "$tmp" >"$file" # preserve inode/ownership of the target file
  else
    rm -f "$patch" "$tmp"
    astro_die "failed to merge configuration into $file"
  fi
  rm -f "$patch" "$tmp"
}

# --- RCON ------------------------------------------------------------------
# Astroneer's console is a plain TCP socket: connect, send the password
# followed by a newline, then newline-terminated DS* commands. Replies are JSON
# without a length prefix or terminator, so reads are bounded by a timeout.

astro_rcon_available() {
  astro_is_true "${ASTRO_RCON_ENABLED:-true}" \
    && [[ -n "${ASTRO_RCON_PORT:-}" && -n "${ASTRO_RCON_PASSWORD:-}" ]]
}

# astro_rcon COMMAND... — sends every command on one connection, echoes the
# raw reply. Returns non-zero when the socket cannot be opened.
astro_rcon() {
  local host="${ASTRO_RCON_HOST:-127.0.0.1}" port="${ASTRO_RCON_PORT:-1234}"
  local timeout="${ASTRO_RCON_TIMEOUT:-5}" cmd line out=''

  # The shell prints its own diagnostic when a /dev/tcp connect fails, so the
  # redirection has to wrap the exec rather than follow it.
  { exec {sock}<>"/dev/tcp/${host}/${port}"; } 2>/dev/null || return 1
  printf '%s\n' "${ASTRO_RCON_PASSWORD}" >&${sock} || {
    exec {sock}>&-
    return 1
  }
  for cmd in "$@"; do
    printf '%s\n' "$cmd" >&${sock} || {
      exec {sock}>&-
      return 1
    }
  done
  # A timed-out or EOF read still leaves whatever arrived in $line, which is how
  # a reply with no terminator is collected.
  while IFS= read -r -t "$timeout" line <&${sock}; do
    out+="$line"$'\n'
  done
  [[ -z "$line" ]] || out+="$line"
  exec {sock}<&- 2>/dev/null || true
  exec {sock}>&- 2>/dev/null || true
  printf '%s' "$out"
}

# --- process helpers -------------------------------------------------------

# astro_server_pids — PIDs whose argv mentions the server executable. Avoids a
# procps dependency by reading /proc directly.
astro_server_pids() {
  local proc cmdline
  for proc in /proc/[0-9]*; do
    [[ -r "$proc/cmdline" ]] || continue
    cmdline="$(tr '\0' ' ' <"$proc/cmdline" 2>/dev/null)" || continue
    [[ "$cmdline" == *AstroServer-Win64-Shipping.exe* ]] || continue
    printf '%s\n' "${proc#/proc/}"
  done
}

astro_server_running() {
  [[ -n "$(astro_server_pids)" ]]
}
