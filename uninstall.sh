#!/usr/bin/env bash
set -Eeuo pipefail

readonly SERVICE_NAME="ice-bridge"
readonly SERVICE_USER="atlas-ice-bridge"
readonly ENV_FILE="/etc/atlas-ice-bridge.env"
readonly BINARY="/usr/local/bin/atlas-ice-bridge"
readonly TOOLCHAIN_DIR="/opt/atlas-ice-bridge"

yes_mode=false
keep_config=false
while (($#)); do
  case "$1" in
    --yes|-y) yes_mode=true ;;
    --keep-config) keep_config=true ;;
    -h|--help)
      printf 'Usage: sudo ./uninstall.sh [--yes] [--keep-config]\n'
      printf 'Stops and removes only the ice-bridge service and its Bridge files.\n'
      exit 0
      ;;
    *) printf 'Unknown option: %s\n' "$1" >&2; exit 2 ;;
  esac
  shift
done

[[ "$EUID" -eq 0 ]] || { printf 'Run as root, for example: sudo ./uninstall.sh\n' >&2; exit 1; }
if [[ "$yes_mode" != true ]]; then
  [[ -r /dev/tty && -w /dev/tty ]] || { printf 'No terminal is available. Pass --yes to confirm removal.\n' >&2; exit 1; }
  printf 'Remove ATLAS//ICE//BRIDGE, its service, binary and toolchain? [y/N] ' >/dev/tty
  IFS= read -r answer </dev/tty || exit 1
  [[ "$answer" =~ ^[Yy]([Ee][Ss])?$ ]] || { printf 'Uninstall cancelled.\n'; exit 0; }
fi

for unit in "${SERVICE_NAME}.service" "atlas-ice-bridge.service"; do
  systemctl disable --now "$unit" >/dev/null 2>&1 || true
done
rm -f -- "/etc/systemd/system/${SERVICE_NAME}.service" "/etc/systemd/system/atlas-ice-bridge.service" "$BINARY"
systemctl daemon-reload
if [[ "$keep_config" != true ]]; then
  rm -f -- "$ENV_FILE"
fi
if getent passwd "$SERVICE_USER" >/dev/null 2>&1; then
  userdel "$SERVICE_USER"
fi
rm -rf -- "$TOOLCHAIN_DIR"

printf 'ATLAS//ICE//BRIDGE has been removed.\n'
if [[ "$keep_config" == true ]]; then
  printf 'The root-only configuration remains at %s.\n' "$ENV_FILE"
fi

