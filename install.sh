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
update_mode=false
while (($#)); do
  case "$1" in
    --yes|-y) yes_mode=true ;;
    --update) update_mode=true ;;
    -h|--help)
      printf 'Usage: sudo ./install.sh [--yes] [--update]\n'
      printf 'Interactive setup is the default. --yes uses environment variables and existing configuration.\n'
      exit 0
      ;;
    *) die "Unknown option: $1" ;;
  esac
  shift
done

[[ "$EUID" -eq 0 ]] || die "Run as root, for example: sudo ./install.sh"
command -v systemctl >/dev/null 2>&1 || die "systemd is required. Run this on the Ubuntu host that runs ATLAS//ICE."

if ! systemctl cat atlas-ice.service >/dev/null 2>&1 && ! command -v atlas-ice >/dev/null 2>&1; then
  printf 'WARNING: No local ATLAS//ICE installation was detected (no atlas-ice.service or atlas-ice command).\n' >&2
  printf 'The Bridge needs ATLAS//ICE on this host and its read-only API enabled before telemetry can work.\n' >&2
  printf 'If ATLAS//ICE is installed under a custom service or path, check ATLAS_URL and the local token after setup.\n\n' >&2
fi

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
  [[ -n "$default_value" ]] && hint="Enter keeps current"
  if [[ "$yes_mode" == true ]]; then
    printf -v "$variable_name" '%s' "${!variable_name:-$default_value}"
    return
  fi
  printf '%s [%s] (input hidden): ' "$prompt" "$hint" >/dev/tty
  IFS= read -r -s answer </dev/tty || die "Could not read the secret for $variable_name."
  printf '\n' >/dev/tty
  printf -v "$variable_name" '%s' "${answer:-$default_value}"
}

ask_optional_secret() {
  local variable_name="$1" prompt="$2" default_value="$3" answer=""
  if [[ "$yes_mode" == true ]]; then
    if [[ "${BRIDGE_PASSWORD+x}" == x ]]; then
      printf -v "$variable_name" '%s' "$BRIDGE_PASSWORD"
    elif [[ "${BRIDGE_DISABLE_PASSWORD:-false}" == true ]]; then
      printf -v "$variable_name" '%s' ""
    else
      printf -v "$variable_name" '%s' "$default_value"
    fi
    return
  fi
  if [[ -n "$default_value" ]]; then
    printf '%s [Enter keeps current; - disables]: ' "$prompt" >/dev/tty
  else
    printf '%s [optional; Enter disables]: ' "$prompt" >/dev/tty
  fi
  IFS= read -r -s answer </dev/tty || die "Could not read the optional secret for $variable_name."
  printf '\n' >/dev/tty
  if [[ "$answer" == "-" ]]; then
    printf -v "$variable_name" '%s' ""
  elif [[ -z "$answer" ]]; then
    printf -v "$variable_name" '%s' "$default_value"
  else
    printf -v "$variable_name" '%s' "$answer"
  fi
}

printf '\nATLAS//ICE//BRIDGE setup\n'
printf 'A small local service on the same Ubuntu host as ATLAS//ICE.\n\n'

atlas_url_default="$(read_existing_value ATLAS_URL)"
atlas_url="${ATLAS_URL:-${atlas_url_default:-http://127.0.0.1:8090}}"
[[ "$atlas_url" =~ ^http://(localhost|127\.0\.0\.1|\[::1\]):[0-9]{1,5}/?$ ]] || die "ATLAS URL must be a loopback HTTP address with an explicit port, such as http://127.0.0.1:8090."
atlas_port="${atlas_url%/}"
atlas_port="${atlas_port##*:}"
(( 10#$atlas_port >= 1 && 10#$atlas_port <= 65535 )) || die "ATLAS URL port must be between 1 and 65535."

atlas_service_reachable() {
  local status
  if status="$(curl --silent --max-time 3 --output /dev/null --write-out '%{http_code}' "${atlas_url%/}/" 2>/dev/null)"; then
    [[ "$status" =~ ^[1-5][0-9]{2}$ ]]
  else
    return 1
  fi
}

if atlas_service_reachable; then
  printf 'Detected a local ATLAS//ICE service at %s.\n' "${atlas_url%/}"
elif [[ "$update_mode" == true ]]; then
  printf 'WARNING: No local ATLAS//ICE service answered at %s; the update will continue.\n' "${atlas_url%/}" >&2
else
  die "No local ATLAS//ICE service answered at ${atlas_url%/}. Start ATLAS//ICE on this host, then rerun the installer."
fi

atlas_token_default="$(read_existing_value ATLAS_READ_ONLY_TOKEN)"
atlas_token="${ATLAS_READ_ONLY_TOKEN:-$atlas_token_default}"
if [[ "$yes_mode" != true ]] && command -v atlas-ice >/dev/null 2>&1; then
  generate_default=false
  if [[ -z "$atlas_token" ]]; then
    generate_default=true
    printf 'No ATLAS read-only token is configured. The installer can generate one here.\n'
  else
    printf 'A stored ATLAS token was found. Generating a new one will replace it and stop the old token from working.\n'
  fi
  if [[ "$generate_default" == true ]]; then
    printf 'Generate a token now with atlas-ice token new? [Y/n]: ' >/dev/tty
  else
    printf 'Generate and replace the stored token now with atlas-ice token new? [y/N]: ' >/dev/tty
  fi
  IFS= read -r generate_answer </dev/tty || die "Could not read the token setup choice."
  if [[ "$generate_default" == true && -z "$generate_answer" ]]; then
    generate_answer=y
  fi
  if [[ "$generate_answer" =~ ^[Yy]([Ee][Ss])?$ ]]; then
    printf 'Generating the ATLAS read-only token locally and capturing it for the Bridge...\n'
    if generated_token="$(atlas-ice token new)"; then
      [[ "$generated_token" =~ ^[a-f0-9]{64}$ ]] || die "ATLAS//ICE generated a token, but the installer could not safely read its output. Run sudo atlas-ice token new manually and rerun setup."
      atlas_token="$generated_token"
      unset generated_token
      printf 'Token generated and captured. The token itself was not printed.\n'
    else
      die "Could not generate the ATLAS token. Check ATLAS//ICE and rerun setup."
    fi
  else
    ask_secret atlas_token "ATLAS read-only token from ATLAS//ICE" "$atlas_token"
  fi
else
  ask_secret atlas_token "ATLAS read-only token from ATLAS//ICE" "$atlas_token"
fi
while [[ -z "$atlas_token" ]]; do
  printf 'WARNING: No ATLAS read-only token was entered. The API check was not sent.\n' >&2
  [[ "$yes_mode" != true ]] || die "A token is required with --yes. Set ATLAS_READ_ONLY_TOKEN or configure it interactively."
  ask_secret atlas_token "ATLAS read-only token from ATLAS//ICE" "$atlas_token"
done
[[ "$atlas_token" =~ ^[A-Za-z0-9._~+/=-]{32,4096}$ ]] || die "Enter the scoped ATLAS read-only token (32-4096 safe token characters). Do not use the dashboard password."

atlas_api_reachable() {
  local endpoint status index=0
  for endpoint in /api/bridge/v1/state /api/bridge/v1/timelapse; do
    index=$((index + 1))
    printf 'Checking ATLAS endpoint %s (%s/2)... ' "${endpoint##*/}" "$index"
    if status="$(curl --config - --silent --show-error --max-time 5 --output /dev/null --write-out '%{http_code}' 2>/dev/null <<EOF
header = "Authorization: Bearer ${atlas_token}"
header = "Accept: application/json"
url = "${atlas_url%/}${endpoint}"
EOF
    )"; then
      printf 'HTTP %s\n' "$status"
    else
      status=000
      printf 'connection failed (HTTP %s)\n' "$status"
    fi
    [[ "$status" == 200 ]] || return 1
  done
}

if [[ "$update_mode" == true ]]; then
  if ! atlas_api_reachable; then
    printf 'WARNING: ATLAS//ICE did not accept the stored read-only token during this update.\n' >&2
    printf 'The update will continue; Home Assistant will show the ATLAS API status and last successful poll.\n' >&2
  else
    printf 'ATLAS//ICE read-only API connection verified.\n'
  fi
else
  while ! atlas_api_reachable; do
    printf 'ERROR: ATLAS//ICE did not return both read-only Bridge endpoints with that token.\n' >&2
    printf 'Check that ATLAS//ICE v1.50.0 or newer is running and that the token from `sudo atlas-ice token new` is active.\n' >&2
    if [[ "$yes_mode" == true ]]; then
      die "A successful ATLAS//ICE token check is required for a new installation. Correct the token/API and rerun install.sh."
    fi
    while true; do
      printf 'Enter a replacement ATLAS read-only token (hidden), or type q to cancel: ' >/dev/tty
      IFS= read -r -s retry_token </dev/tty || die "Could not read a replacement token."
      printf '\n' >/dev/tty
      [[ "$retry_token" != q && "$retry_token" != Q ]] || die "Bridge setup stopped."
      if [[ -z "$retry_token" ]]; then
        printf 'WARNING: No token was entered. The previous token will not be retried; enter a token or q to cancel.\n' >&2
        continue
      fi
      [[ "$retry_token" =~ ^[A-Za-z0-9._~+/=-]{32,4096}$ ]] || {
        printf 'That value does not look like a scoped ATLAS read-only token.\n' >&2
        unset retry_token
        continue
      }
      atlas_token="$retry_token"
      unset retry_token
      break
    done
  done
  printf 'ATLAS//ICE read-only API connection verified.\n'
fi

old_listen="$(read_existing_value BRIDGE_LISTEN)"
old_port="${old_listen##*:}"
bridge_port="${BRIDGE_PORT:-${old_port:-8091}}"
ask_value bridge_port "Bridge listen port" "$bridge_port"
[[ "$bridge_port" =~ ^[0-9]{1,5}$ ]] || die "Enter a numeric port between 1 and 65535."
(( 10#$bridge_port >= 1 && 10#$bridge_port <= 65535 )) || die "Enter a numeric port between 1 and 65535."
bridge_listen="0.0.0.0:${bridge_port}"

bridge_password_default="$(read_existing_value BRIDGE_PASSWORD)"
if [[ -z "$bridge_password_default" ]]; then
  bridge_password_default="$(read_existing_value BRIDGE_TOKEN)"
fi
bridge_password="${BRIDGE_PASSWORD:-$bridge_password_default}"
ask_optional_secret bridge_password "Password for Home Assistant access" "$bridge_password_default"
if [[ -n "$bridge_password" ]]; then
  [[ "$bridge_password" =~ ^[A-Za-z0-9._~+/=-]{16,256}$ ]] || die "Use a 16-256 character password containing only letters, numbers, . _ ~ + / = or -. Use '-' at the password prompt to disable authentication."
fi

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
BRIDGE_PASSWORD=${bridge_password}
BRIDGE_LISTEN=${bridge_listen}
POLL_INTERVAL=15s
EOF
chmod 0600 "$ENV_FILE"
unset atlas_token bridge_password

install -o root -g root -m 0644 "$repository_dir/systemd/ice-bridge.service" "/etc/systemd/system/${SERVICE_NAME}.service"
systemctl daemon-reload
systemctl enable "$SERVICE_NAME"
systemctl restart "$SERVICE_NAME"

printf '\nATLAS//ICE//BRIDGE is installed on TCP %s.\n' "$bridge_port"
if [[ -n "$(read_existing_value BRIDGE_PASSWORD)" ]]; then
  printf 'Home Assistant access requires the password you entered. Enter the same password in the integration setup.\n'
else
  printf 'Home Assistant password authentication is disabled; local-network clients can read the numeric API.\n'
fi
printf '\nRestrict TCP %s in the host firewall to Home Assistant and trusted operator devices.\n' "$bridge_port"
printf 'Check service logs with: sudo journalctl -u %s -n 50 --no-pager\n' "$SERVICE_NAME"


