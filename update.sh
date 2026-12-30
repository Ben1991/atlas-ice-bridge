#!/usr/bin/env bash
set -Eeuo pipefail

readonly REPOSITORY="${ATLAS_ICE_BRIDGE_REPOSITORY:-Ben1991/atlas-ice-bridge}"

[[ "$EUID" -eq 0 ]] || { printf 'Run as root, for example: sudo ./update.sh\n' >&2; exit 1; }
command -v systemctl >/dev/null 2>&1 || { printf 'systemd is required on the ATLAS//ICE host.\n' >&2; exit 1; }

tmp_dir="$(mktemp -d)"
cleanup() { rm -rf -- "$tmp_dir"; }
trap cleanup EXIT

missing=()
command -v git >/dev/null 2>&1 || missing+=(git)
command -v curl >/dev/null 2>&1 || missing+=(curl)
if ((${#missing[@]})); then
  command -v apt-get >/dev/null 2>&1 || { printf 'apt-get is required for missing tools: %s\n' "${missing[*]}" >&2; exit 1; }
  export DEBIAN_FRONTEND=noninteractive
  apt-get update
  apt-get install -y --no-install-recommends "${missing[@]}"
fi

source_dir="$tmp_dir/source"
printf 'Fetching the current ATLAS//ICE//BRIDGE source...\n'
git clone --quiet --depth 1 "https://github.com/${REPOSITORY}.git" "$source_dir"
printf 'Rebuilding and updating the Bridge while preserving its root-only configuration...\n'
bash "$source_dir/install.sh" --yes

