#!/usr/bin/env bash
# Build-time helper: download, verify and unpack a Proton build.
#
#   fetch-proton.sh <flavour> <version> <arch> <dest>
#
#   flavour  ge       GloriousEggroll/proton-ge-custom
#            cachyos  CachyOS/proton-cachyos
#   version  release tag, e.g. GE-Proton11-5 or cachyos-11.0-20260703-slr
#   arch     asset variant: x86_64 (default) or, for cachyos, x86_64_v3
#   dest     directory to unpack into; <dest>/proton must exist afterwards
#
# Every flavour publishes a .sha512sum next to the tarball, and it is always
# checked. Asset naming has changed across releases (GE-Proton 10.x has no arch
# suffix, 11.x does), so candidates are tried in order.
set -Eeuo pipefail

usage() {
  echo "usage: $(basename "$0") <ge|cachyos> <version> <arch> <dest>" >&2
  exit 2
}

[[ $# -eq 4 ]] || usage
flavour="$1"
version="$2"
arch="${3:-x86_64}"
dest="$4"

case "$flavour" in
  ge)
    base="https://github.com/GloriousEggroll/proton-ge-custom/releases/download/${version}"
    # 11.x: GE-Proton11-5-x86_64.tar.gz — 10.x and older: GE-Proton10-34.tar.gz
    candidates=("${version}-${arch}.tar.gz" "${version}.tar.gz")
    ;;
  cachyos)
    base="https://github.com/CachyOS/proton-cachyos/releases/download/${version}"
    candidates=("proton-${version}-${arch}.tar.xz")
    ;;
  *)
    echo "unknown Proton flavour '$flavour'" >&2
    usage
    ;;
esac

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$dest"

for asset in "${candidates[@]}"; do
  sums="${asset%.tar.*}.sha512sum"
  echo "trying ${base}/${sums}"
  curl -fsSL -o "${work}/${sums}" "${base}/${sums}" || continue

  echo "downloading ${base}/${asset}"
  curl -fsSL -o "${work}/${asset}" "${base}/${asset}"

  # The published file names the archive, so verify from inside the work dir.
  (cd "$work" && sha512sum -c "$sums")

  # Every flavour ships a single top-level directory.
  tar -xf "${work}/${asset}" -C "$dest" --strip-components=1

  if [[ ! -x "${dest}/proton" ]]; then
    echo "unpacked ${asset} but ${dest}/proton is missing or not executable" >&2
    exit 1
  fi

  echo "installed ${flavour} ${version} (${asset}) into ${dest}"
  exit 0
done

echo "no downloadable asset for flavour=${flavour} version=${version} arch=${arch}" >&2
echo "tried: ${candidates[*]}" >&2
exit 1
