#!/usr/bin/env bash
set -Eeuo pipefail

readonly GO_VERSION="1.27.5"
readonly ENV_FILE="/etc/atlas-ice-bridge.env"
readonly SERVICE_NAME="ice-bridge"
readonly SERVICE_USER="atlas-ice-bridge"
readonly REPOSITORY="${ATLAS_ICE_BRIDGE_REPOSITORY:-Ben1991/atlas-ice-bridge}"

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

yes_mode=false
while (($#)); do
  case "$1" in
    --yes|-y) yes_mode=true ;;
    -h|--help)
      printf 'Usage: sudo ./install.sh [--yes]\n'
      printf 'Interactive setup is the default. --yes uses environment variables and existing configuration.\n'
      exit 0
      ;;
    *) die "Unknown option: $1" ;;
  esac
  shift
done

[[ "$EUID" -eq 0 ]] || die "Run as root, for example: sudo ./install.sh"
command -v systemctl >/dev/null 2>&1 || die "systemd is required. Run this on the Ubuntu host that runs ATLAS//ICE."

if [[ -r /etc/os-release ]]; then
  # shellcheck disable=SC1091
  . /etc/os-release
fi
[[ "${ID:-}" == ubuntu ]] || die "This installer is designed for Ubuntu with systemd. Detected: ${PRETTY_NAME:-unknown}."

tmp_dir="$(mktemp -d)"
cleanup() { rm -rf -- "$tmp_dir"; }
trap cleanup EXIT
trap 'printf "ERROR: installer failed at line %s. Check the message above.\n" "$LINENO" >&2' ERR

install_missing_packages() {
  local command_name package_name item
  local -a packages=()
  for item in "$@"; do
    command_name="${item%%:*}"
    package_name="${item#*:}"
    if ! command -v "$command_name" >/dev/null 2>&1; then
      packages+=("$package_name")
    fi
  done
  if ((${#packages[@]})); then
    command -v apt-get >/dev/null 2>&1 || die "apt-get is required to install missing tools: ${packages[*]}"
    printf 'Installing only missing system packages: %s\n' "${packages[*]}"
    export DEBIAN_FRONTEND=noninteractive
    apt-get update
    apt-get install -y --no-install-recommends "${packages[@]}"
  fi
}

repository_dir=""
script_path="${BASH_SOURCE[0]:-}"
if [[ -n "$script_path" && -f "$script_path" ]]; then
  candidate_dir="$(cd -- "$(dirname -- "$script_path")" && pwd -P)"
  if [[ -f "$candidate_dir/go.mod" && -f "$candidate_dir/systemd/ice-bridge.service" ]]; then
    repository_dir="$candidate_dir"
  fi
fi

if [[ -z "$repository_dir" ]]; then
  install_missing_packages git:git curl:curl
  repository_dir="$tmp_dir/source"
  printf 'Fetching the Bridge source from %s...\n' "$REPOSITORY"
  git clone --quiet --depth 1 "https://github.com/${REPOSITORY}.git" "$repository_dir"
fi

install_missing_packages curl:curl tar:tar sha256sum:coreutils openssl:openssl

read_existing_value() {
  local wanted="$1" line found=""
  [[ -f "$ENV_FILE" ]] || { printf ''; return; }
  while IFS= read -r line; do
    if [[ "$line" == "$wanted="* ]]; then
      found="${line#*=}"
    fi
  done < "$ENV_FILE"
  printf '%s' "$found"
}

interactive=false
if [[ "$yes_mode" != true && -r /dev/tty && -w /dev/tty ]]; then
  interactive=true
fi
if [[ "$yes_mode" != true && "$interactive" != true ]]; then
  die "No terminal is available. Use a terminal or pass --yes with the required environment variables."
fi

ask_value() {
  local variable_name="$1" prompt="$2" default_value="$3" answer=""
  if [[ "$yes_mode" == true ]]; then
    printf -v "$variable_name" '%s' "${!variable_name:-$default_value}"
    return
  fi
  printf '%s [%s]: ' "$prompt" "$default_value" >/dev/tty
  IFS= read -r answer </dev/tty || die "Could not read the setup value for $variable_name."
  printf -v "$variable_name" '%s' "${answer:-$default_value}"
}

ask_secret() {
  local variable_name="$1" prompt="$2" default_value="$3" answer="" hint="required"
  [[ -n "$default_value" ]] && hint="keep existing"
  if [[ "$yes_mode" == true ]]; then
    printf -v "$variable_name" '%s' "${!variable_name:-$default_value}"
    return
  fi
  printf '%s [%s] (input hidden): ' "$prompt" "$hint" >/dev/tty
  IFS= read -r -s answer </dev/tty || die "Could not read the secret for $variable_name."
  printf '\n' >/dev/tty
  printf -v "$variable_name" '%s' "${answer:-$default_value}"
}

printf '\nATLAS//ICE//BRIDGE setup\n'
printf 'A small local service on the same Ubuntu host as ATLAS//ICE.\n\n'

atlas_url_default="$(read_existing_value ATLAS_URL)"
atlas_url="${ATLAS_URL:-${atlas_url_default:-http://127.0.0.1:8090}}"
ask_value atlas_url "ATLAS URL on this host" "$atlas_url"
[[ "$atlas_url" =~ ^http://(localhost|127\.0\.0\.1|\[::1\]):[0-9]{1,5}/?$ ]] || die "ATLAS URL must be a loopback HTTP address with an explicit port, such as http://127.0.0.1:8090."
atlas_port="${atlas_url%/}"
atlas_port="${atlas_port##*:}"
(( 10#$atlas_port >= 1 && 10#$atlas_port <= 65535 )) || die "ATLAS URL port must be between 1 and 65535."

atlas_token_default="$(read_existing_value ATLAS_READ_ONLY_TOKEN)"
atlas_token="${ATLAS_READ_ONLY_TOKEN:-$atlas_token_default}"
ask_secret atlas_token "ATLAS read-only token from ATLAS//ICE" "$atlas_token"
[[ "$atlas_token" =~ ^[A-Za-z0-9._~+/=-]{32,4096}$ ]] || die "Enter the scoped ATLAS read-only token (32-4096 safe token characters). Do not use the dashboard password."

old_listen="$(read_existing_value BRIDGE_LISTEN)"
old_port="${old_listen##*:}"
bridge_port="${BRIDGE_PORT:-${old_port:-8091}}"
ask_value bridge_port "Bridge listen port" "$bridge_port"
[[ "$bridge_port" =~ ^[0-9]{1,5}$ ]] || die "Enter a numeric port between 1 and 65535."
(( 10#$bridge_port >= 1 && 10#$bridge_port <= 65535 )) || die "Enter a numeric port between 1 and 65535."
bridge_listen="0.0.0.0:${bridge_port}"

bridge_token_default="$(read_existing_value BRIDGE_TOKEN)"
bridge_token="${BRIDGE_TOKEN:-$bridge_token_default}"
new_bridge_token=false
if [[ -z "$bridge_token" ]]; then
  bridge_token="$(openssl rand -hex 32)"
  new_bridge_token=true
elif [[ -z "$bridge_token_default" ]]; then
  new_bridge_token=true
fi
[[ "$bridge_token" =~ ^[A-Za-z0-9._~+/=-]{32,4096}$ ]] || die "BRIDGE_TOKEN must contain 32-4096 safe token characters."

go_bin="$(command -v go || true)"
go_ok=false
if [[ -n "$go_bin" ]]; then
  go_version="$("$go_bin" version 2>/dev/null | awk '{print $3}' | sed 's/^go//')"
  if [[ "$go_version" =~ ^([0-9]+)\.([0-9]+) ]]; then
    go_major="${BASH_REMATCH[1]}"
    go_minor="${BASH_REMATCH[2]}"
    if (( go_major > 1 || (go_major == 1 && go_minor >= 26) )); then
      go_ok=true
    fi
  fi
fi

if [[ "$go_ok" != true ]]; then
  install_missing_packages curl:curl tar:tar sha256sum:coreutils
  case "$(uname -m)" in
    x86_64) go_arch="amd64"; go_sha="174b28eaedab04ef98bf14ee72d24122d14f66fcde618c76028b61d9f88fff91" ;;
    aarch64) go_arch="arm64"; go_sha="6646f0fca41f88090aef3ebbfc2b93a80b33c329f16f8a140302809eea0ebbdb" ;;
    armv6l|armv7l) go_arch="armv6l"; go_sha="405cb7f96e3be002c3751cff0ee4ac18a64358e3bb7c4a33321e91efbaca8b66" ;;
    *) die "No verified Go toolchain is configured for $(uname -m). Install Go 1.26 or newer, then rerun the installer." ;;
  esac
  go_archive="go${GO_VERSION}.linux-${go_arch}.tar.gz"
  printf '\nInstalling the pinned Go %s toolchain for %s...\n' "$GO_VERSION" "$go_arch"
  curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 --output "$tmp_dir/$go_archive" "https://go.dev/dl/$go_archive"
  printf '%s  %s\n' "$go_sha" "$tmp_dir/$go_archive" | sha256sum --check --status || die "Go archive checksum did not match. Nothing was installed."
  mkdir "$tmp_dir/go"
  tar -xzf "$tmp_dir/$go_archive" -C "$tmp_dir/go" --strip-components=1
  toolchain_dir="/opt/atlas-ice-bridge/toolchains/go${GO_VERSION}"
  if [[ ! -x "$toolchain_dir/bin/go" ]]; then
    [[ ! -e "$toolchain_dir" ]] || die "Incomplete toolchain directory already exists: $toolchain_dir"
    install -d -m 0755 "$(dirname -- "$toolchain_dir")"
    mv -- "$tmp_dir/go" "$toolchain_dir"
  fi
  go_bin="$toolchain_dir/bin/go"
fi

printf '\nBuilding ATLAS//ICE//BRIDGE...\n'
"$go_bin" -C "$repository_dir" build -trimpath -ldflags='-s -w' -o "$tmp_dir/atlas-ice-bridge" ./cmd/bridge

if ! getent passwd "$SERVICE_USER" >/dev/null; then
  useradd --system --no-create-home --shell /usr/sbin/nologin "$SERVICE_USER"
fi

install -o root -g root -m 0755 "$tmp_dir/atlas-ice-bridge" /usr/local/bin/atlas-ice-bridge
# Remove only the previous Bridge unit name from early local installs.
systemctl disable --now atlas-ice-bridge.service >/dev/null 2>&1 || true
rm -f -- /etc/systemd/system/atlas-ice-bridge.service
install -o root -g root -m 0600 /dev/null "$ENV_FILE"
cat >"$ENV_FILE" <<EOF
ATLAS_URL=${atlas_url%/}
ATLAS_READ_ONLY_TOKEN=${atlas_token}
BRIDGE_TOKEN=${bridge_token}
BRIDGE_LISTEN=${bridge_listen}
POLL_INTERVAL=15s
EOF
chmod 0600 "$ENV_FILE"
unset atlas_token bridge_token

install -o root -g root -m 0644 "$repository_dir/systemd/ice-bridge.service" "/etc/systemd/system/${SERVICE_NAME}.service"
systemctl daemon-reload
systemctl enable "$SERVICE_NAME"
systemctl restart "$SERVICE_NAME"

printf '\nATLAS//ICE//BRIDGE is installed on TCP %s.\n' "$bridge_port"
if [[ "$new_bridge_token" == true ]]; then
  # The new token is displayed once so it can be entered in Home Assistant.
  bridge_token="$(read_existing_value BRIDGE_TOKEN)"
  printf 'Enter this Bridge token in Home Assistant now; it will not be printed again:\n%s\n' "$bridge_token"
else
  printf 'The existing Bridge token was kept.\n'
fi
printf '\nRestrict TCP %s in the host firewall to Home Assistant and trusted operator devices.\n' "$bridge_port"
printf 'Check service logs with: sudo journalctl -u %s -n 50 --no-pager\n' "$SERVICE_NAME"

