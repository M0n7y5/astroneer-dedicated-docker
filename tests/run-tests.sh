#!/usr/bin/env bash
# Host-runnable tests for the configuration layer. No container, no network.
#
#   ./tests/run-tests.sh
set -Eeuo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOTFS="$REPO_ROOT/rootfs"
PASS=0
FAIL=0

pass() {
  PASS=$((PASS + 1))
  printf '  ok   %s\n' "$1"
}
fail() {
  FAIL=$((FAIL + 1))
  printf '  FAIL %s\n' "$1"
  [[ $# -lt 2 ]] || printf '       %s\n' "$2"
}

check_eq() {
  local name="$1" expected="$2" actual="$3"
  if [[ "$expected" == "$actual" ]]; then
    pass "$name"
  else
    fail "$name" "expected: $(printf '%q' "$expected")"
    printf '       actual:   %s\n' "$(printf '%q' "$actual")"
  fi
}

check_contains() {
  local name="$1" needle="$2" haystack="$3"
  if [[ "$haystack" == *"$needle"* ]]; then
    pass "$name"
  else
    fail "$name" "missing: $needle"
    printf '       in:\n%s\n' "$haystack"
  fi
}

check_absent() {
  local name="$1" needle="$2" haystack="$3"
  if [[ "$haystack" != *"$needle"* ]]; then
    pass "$name"
  else
    fail "$name" "unexpectedly present: $needle"
  fi
}

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

export ASTRO_LIB_DIR="$ROOTFS/usr/local/lib/astroneer"
# shellcheck source=../rootfs/usr/local/lib/astroneer/lib.sh
source "$ASTRO_LIB_DIR/lib.sh"

# ---------------------------------------------------------------------------
echo 'ini-merge:'

target="$WORK/a.ini"
printf '%s\r\n' '[/Script/Astro.AstroServerSettings]' 'ServerName=Old' '; a comment' 'UntouchedKey=keep' >"$target"
printf '%s\t%s\t%s\n' \
  '/Script/Astro.AstroServerSettings' ServerName New \
  '/Script/Astro.AstroServerSettings' PublicIP 203.0.113.10 \
  | astro_ini_apply "$target"
out="$(cat "$target")"
check_contains 'rewrites an existing key' 'ServerName=New' "$out"
check_absent 'drops the old value' 'ServerName=Old' "$out"
check_contains 'appends a new key to the section' 'PublicIP=203.0.113.10' "$out"
check_contains 'keeps unrelated keys' 'UntouchedKey=keep' "$out"
check_contains 'keeps comments' '; a comment' "$out"
check_eq 'strips CRLF' '' "$(tr -d '\n' <"$target" | tr -cd '\r')"

target="$WORK/b.ini"
: >"$target"
printf '%s\t%s\t%s\n' URL Port 8777 SystemSettings net.AllowEncryption True | astro_ini_apply "$target"
check_eq 'creates missing sections' '[URL]
Port=8777

[SystemSettings]
net.AllowEncryption=True' "$(sed '/^$/d;1{/^$/d}' "$target" | awk 'BEGIN{first=1} /^\[/{if(!first) print ""; first=0} {print}')"

target="$WORK/c.ini"
printf '%s\n' '[S]' 'Dup=1' 'Other=x' 'Dup=2' >"$target"
printf '%s\t%s\t%s\n' S Dup 9 | astro_ini_apply "$target"
check_eq 'collapses duplicate scalar keys' '[S]
Dup=9
Other=x' "$(cat "$target")"

target="$WORK/d.ini"
printf '%s\n' '[A]' 'PlayerProperties=(PlayerFirstJoinName="one")' 'PlayerProperties=(PlayerFirstJoinName="two")' >"$target"
printf '%s\t%s\t%s\n' A ServerName Test | astro_ini_apply "$target"
check_eq 'preserves repeated keys it is not asked to touch' '[A]
PlayerProperties=(PlayerFirstJoinName="one")
PlayerProperties=(PlayerFirstJoinName="two")
ServerName=Test' "$(cat "$target")"

target="$WORK/e.ini"
printf '%s\n' '[A]' 'Keep=1' '[B]' 'Keep=2' >"$target"
printf '%s\t%s\t%s\n' A New a B New b | astro_ini_apply "$target"
check_eq 'appends into the right section' '[A]
Keep=1
New=a
[B]
Keep=2
New=b' "$(cat "$target")"

check_eq 'ini_get reads a value' '203.0.113.10' "$(astro_ini_get "$WORK/a.ini" '/Script/Astro.AstroServerSettings' PublicIP)"
check_eq 'ini_get ignores other sections' '' "$(astro_ini_get "$WORK/e.ini" B Keep2)"

# ---------------------------------------------------------------------------
echo 'public ipv4 validation:'

# astro_is_public_ipv4 lives in astro-config; pull it in without running main.
eval "$(sed -n '/^astro_is_public_ipv4()/,/^}/p' "$ROOTFS/usr/local/bin/astro-config")"
for ip in 203.0.113.10 8.8.8.8 1.1.1.1; do
  if astro_is_public_ipv4 "$ip"; then pass "accepts $ip"; else fail "accepts $ip"; fi
done
for ip in 10.0.0.5 192.168.1.10 172.16.0.1 172.31.255.255 127.0.0.1 169.254.1.1 100.64.0.1 0.0.0.0 224.0.0.1 nope 1.2.3 999.1.1.1; do
  if astro_is_public_ipv4 "$ip"; then fail "rejects $ip"; else pass "rejects $ip"; fi
done
if astro_is_public_ipv4 172.32.0.1; then pass 'accepts 172.32.0.1 (outside the private block)'; else fail 'accepts 172.32.0.1'; fi

# ---------------------------------------------------------------------------
echo 'astro-config end to end:'

run_config() {
  env -i \
    PATH="$PATH" HOME="$WORK/home" ASTRO_LIB_DIR="$ASTRO_LIB_DIR" \
    ASTRO_DATA_DIR="$WORK/data" ASTRO_BACKUP_DIR="$WORK/backups" \
    ASTRO_PORT=9001 ASTRO_PUBLIC_IP=203.0.113.10 \
    ASTRO_SERVER_NAME='Test Server' ASTRO_OWNER_NAME='SomeOwner' \
    ASTRO_SERVER_PASSWORD='hunter2' \
    ASTRO_RCON_ENABLED=true ASTRO_RCON_PORT=1234 ASTRO_RCON_PASSWORD=secret \
    "$@" \
    bash "$ROOTFS/usr/local/bin/astro-config"
}
settings="$WORK/data/server/Astro/Saved/Config/WindowsServer/AstroServerSettings.ini"
engine="$WORK/data/server/Astro/Saved/Config/WindowsServer/Engine.ini"

out="$(run_config ASTRO_MAX_PLAYERS=6 ASTROSETTING_CustomThing=42 2>&1)" || fail 'astro-config runs' "$out"
check_contains 'writes PublicIP' 'PublicIP=203.0.113.10' "$(cat "$settings")"
check_contains 'writes ServerName' 'ServerName=Test Server' "$(cat "$settings")"
check_contains 'writes OwnerName' 'OwnerName=SomeOwner' "$(cat "$settings")"
check_contains 'writes OwnerGuid=0 on a fresh server' 'OwnerGuid=0' "$(cat "$settings")"
check_contains 'writes the password' 'ServerPassword=hunter2' "$(cat "$settings")"
check_contains 'writes MaximumPlayerCount' 'MaximumPlayerCount=6' "$(cat "$settings")"
check_contains 'writes the console port' 'ConsolePort=1234' "$(cat "$settings")"
check_contains 'passes ASTROSETTING_* through' 'CustomThing=42' "$(cat "$settings")"
check_contains 'writes the engine port' 'Port=9001' "$(cat "$engine")"
check_contains 'enables encryption by default' 'net.AllowEncryption=True' "$(cat "$engine")"
check_contains 'writes the settings section header' '[/Script/Astro.AstroServerSettings]' "$(cat "$settings")"

# An owner GUID the server resolved must survive later boots.
sed -i 's/^OwnerGuid=0$/OwnerGuid=76561198000000000/' "$settings"
run_config >/dev/null 2>&1
check_contains 'keeps a resolved OwnerGuid' 'OwnerGuid=76561198000000000' "$(cat "$settings")"

# Hand edits to keys without a variable survive.
printf 'HandEdited=yes\n' >>"$settings"
run_config >/dev/null 2>&1
check_contains 'keeps hand-edited keys' 'HandEdited=yes' "$(cat "$settings")"

# Overlay files win.
mkdir -p "$WORK/data/config"
printf '%s\n' '[/Script/Astro.AstroServerSettings]' 'ServerName=From Overlay' >"$WORK/data/config/AstroServerSettings.ini"
printf '%s\n' '[SystemSettings]' 'net.AllowEncryption=False' >"$WORK/data/config/Engine.ini"
run_config >/dev/null 2>&1
check_contains 'overlay overrides the environment' 'ServerName=From Overlay' "$(cat "$settings")"
check_contains 'overlay overrides engine settings' 'net.AllowEncryption=False' "$(cat "$engine")"
rm -f "$WORK/data/config"/*.ini

# Encryption toggle.
run_config ASTRO_ENCRYPTION=false >/dev/null 2>&1
check_contains 'ASTRO_ENCRYPTION=false disables encryption' 'net.AllowEncryption=False' "$(cat "$engine")"

# ENGINESETTING_<Section>__<Key> passthrough.
run_config 'ENGINESETTING_/Script/Engine.GameSession__MaxPlayers=8' >/dev/null 2>&1
check_contains 'ENGINESETTING_* passthrough' '[/Script/Engine.GameSession]' "$(cat "$engine")"
check_contains 'ENGINESETTING_* value' 'MaxPlayers=8' "$(cat "$engine")"

# Leaving config unmanaged must not touch the files.
before="$(cat "$settings")"
run_config ASTRO_MANAGE_CONFIG=false >/dev/null 2>&1
check_eq 'ASTRO_MANAGE_CONFIG=false leaves the file alone' "$before" "$(cat "$settings")"

# A private address must be refused: the retail server exits on its own when
# PublicIP is not routable, so failing fast is the only useful behaviour.
out="$(run_config ASTRO_PUBLIC_IP=192.168.1.50 2>&1 || true)"
check_contains 'refuses a private PublicIP' 'not a routable IPv4 address' "$out"
out="$(run_config ASTRO_PUBLIC_IP=192.168.1.50 ASTRO_ALLOW_PRIVATE_IP=true 2>&1 || true)"
check_contains 'ASTRO_ALLOW_PRIVATE_IP downgrades it to a warning' 'will most likely exit' "$out"
check_contains 'and still writes the address' 'PublicIP=192.168.1.50' "$(cat "$settings")"

# Regression: helpers must not leak log lines into values captured with $(...).
# A domain lookup exercises the same code path as the HTTPS lookup without
# needing the network.
run_config ASTRO_PUBLIC_IP= ASTRO_PUBLIC_DOMAIN=localhost ASTRO_ALLOW_PRIVATE_IP=true >/dev/null 2>&1 || true
check_eq 'PublicIP holds only the address' 'PublicIP=127.0.0.1' "$(grep '^PublicIP=' "$settings")"
check_eq 'no stray section headers' '1' "$(grep -c '^\[' "$settings")"

# ---------------------------------------------------------------------------
echo 'secret files:'
printf 'from-file\n' >"$WORK/secret"
out="$(
  export ASTRO_SERVER_PASSWORD_FILE="$WORK/secret"
  astro_load_secret_files >/dev/null
  printf '%s' "${ASTRO_SERVER_PASSWORD:-unset}"
)"
check_eq 'FOO_FILE populates FOO' 'from-file' "$out"

echo
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
