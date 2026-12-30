#!/usr/bin/env bash
set -Eeuo pipefail

readonly GO_VERSION="1.27.5"
readonly ENV_FILE="/etc/atlas-ice-bridge.env"
readonly SERVICE_NAME="atlas-ice-bridge"
readonly SERVICE_USER="atlas-ice-bridge"
readonly REPO_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

if [[ "${EUID}" -ne 0 ]]; then
  die "Run this installer with sudo: sudo ./install.sh"
fi

for command_name in curl tar sha256sum openssl systemctl; do
  command -v "$command_name" >/dev/null 2>&1 || die "Required command not found: $command_name"
done

printf '\nATLAS//ICE//BRIDGE setup\n'
printf 'This installs the Bridge on the same Ubuntu host as ATLAS//ICE.\n\n'
printf 'ATLAS URL [http://127.0.0.1:8090]: '
IFS= read -r atlas_url
atlas_url="${atlas_url:-http://127.0.0.1:8090}"

printf 'ATLAS read-only token (from ATLAS//ICE; input hidden): '
IFS= read -r -s atlas_token
printf '\n'
[[ "${#atlas_token}" -ge 32 ]] || die "The ATLAS read-only token must be at least 32 characters. Do not enter the dashboard password."

printf 'Bridge listen port [8091]: '
IFS= read -r bridge_port
bridge_port="${bridge_port:-8091}"
[[ "$bridge_port" =~ ^[0-9]{1,5}$ ]] || die "Enter a numeric TCP port between 1 and 65535."
(( 10#$bridge_port >= 1 && 10#$bridge_port <= 65535 )) || die "Enter a numeric TCP port between 1 and 65535."
bridge_listen="0.0.0.0:${bridge_port}"
bridge_token="$(openssl rand -hex 32)"

go_bin="$(command -v go || true)"
go_ok=false
if [[ -n "$go_bin" ]]; then
  go_version="$("$go_bin" version | awk '{print $3}' | sed 's/^go//')"
  if [[ "$go_version" =~ ^([0-9]+)\.([0-9]+) ]]; then
    major="${BASH_REMATCH[1]}"
    minor="${BASH_REMATCH[2]}"
    if (( major > 1 || (major == 1 && minor >= 26) )); then
      go_ok=true
    fi
  fi
fi

tmp_dir="$(mktemp -d)"
trap 'rm -rf -- "$tmp_dir"' EXIT

if [[ "$go_ok" != true ]]; then
  case "$(uname -m)" in
    x86_64) go_arch="amd64"; go_sha="174b28eaedab04ef98bf14ee72d24122d14f66fcde618c76028b61d9f88fff91" ;;
    aarch64) go_arch="arm64"; go_sha="6646f0fca41f88090aef3ebbfc2b93a80b33c329f16f8a140302809eea0ebbdb" ;;
    armv6l|armv7l) go_arch="armv6l"; go_sha="405cb7f96e3be002c3751cff0ee4ac18a64358e3bb7c4a33321e91efbaca8b66" ;;
    *) die "No verified Go toolchain is configured for $(uname -m). Install Go 1.26 or newer, then rerun this script." ;;
  esac
  go_archive="go${GO_VERSION}.linux-${go_arch}.tar.gz"
  go_url="https://go.dev/dl/${go_archive}"
  printf '\nDownloading Go %s for %s and verifying its SHA-256 checksum...\n' "$GO_VERSION" "$go_arch"
  curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 --output "$tmp_dir/$go_archive" "$go_url"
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
"$go_bin" -C "$REPO_DIR" build -trimpath -ldflags='-s -w' -o "$tmp_dir/atlas-ice-bridge" ./cmd/bridge

if ! getent passwd "$SERVICE_USER" >/dev/null; then
  useradd --system --no-create-home --shell /usr/sbin/nologin "$SERVICE_USER"
fi

install -o root -g root -m 0755 "$tmp_dir/atlas-ice-bridge" /usr/local/bin/atlas-ice-bridge
install -o root -g root -m 0600 /dev/null "$ENV_FILE"
cat >"$ENV_FILE" <<EOF
ATLAS_URL=${atlas_url}
ATLAS_READ_ONLY_TOKEN=${atlas_token}
BRIDGE_TOKEN=${bridge_token}
BRIDGE_LISTEN=${bridge_listen}
POLL_INTERVAL=15s
EOF
chmod 0600 "$ENV_FILE"
unset atlas_token

install -o root -g root -m 0644 "$REPO_DIR/systemd/atlas-ice-bridge.service" "/etc/systemd/system/${SERVICE_NAME}.service"
systemctl daemon-reload
systemctl enable --now "$SERVICE_NAME"

printf '\nATLAS//ICE//BRIDGE is installed. Service status:\n'
systemctl --no-pager --full status "$SERVICE_NAME" || true
printf '\nEnter this Bridge token in the Home Assistant integration setup. It is shown only once here:\n%s\n' "$bridge_token"
printf '\nThe Bridge listens on TCP %s. Restrict that port in your host firewall to Home Assistant and trusted operator devices.\n' "$bridge_port"
printf 'If Home Assistant reports unavailable data, check the upstream read-only token and run: sudo journalctl -u %s -n 50 --no-pager\n' "$SERVICE_NAME"

