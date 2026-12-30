# ATLAS//ICE//BRIDGE

**One local bridge. The useful numbers, where you need them.**

ATLAS//ICE watches the doors. The Bridge carries a small, read-only view of that activity to Home Assistant on the same local network. No cloud account, MQTT broker or dashboard password in Home Assistant.

The Bridge runs on the ATLAS//ICE host. It polls the local ATLAS API once, keeps only the counters listed below, and serves those numbers to Home Assistant. The Home Assistant integration finds the Bridge automatically over mDNS/Zeroconf. If multicast discovery is blocked on your network, add the host address and port manually.

> This is the deliberately small first release. It leaves out attacker addresses, commands, replays, live shell sessions and progression/game data. Those values are sensitive or untrusted text, and Home Assistant stores sensor history. The Bridge only forwards counters and stage totals.

## What Home Assistant gets

| Entity | Source | Unit | Meaning |
|---|---|---:|---|
| Open tarpit connections | `now` | count | Connections currently held in the SSH tarpit. Other traps are not counted. |
| Attacker time in traps | `seconds` | seconds | Cumulative time attackers have spent in traps. |
| Bans | `bans` | count | Cumulative recorded bans. |
| AI shell sessions | `ai` | count | Cumulative sessions started in the fake shell. |
| Community addresses | `community` | count | Number of addresses in the community blocklist. |
| Tarpit stage events | `stages[0]` | count | Events reaching the tarpit stage. |
| Decoy and shell stage events | `stages[1]` | count | Events reaching a decoy or shell. |
| Ban stage events | `stages[2]` | count | Events reaching the ban stage. |
| Attacks in the last 7 days | `timelapse.events + timelapse.unplaced` | count | All located and unlocated attacks in the seven-day window. |
| `<decoy> hits` | `decoys.<id>.hits` | count | Cumulative interactions for each configured decoy. |

Entities update from one shared poll every 15 seconds. Home Assistant records numeric state history; the Bridge never forwards the upstream feed, IP addresses, shell commands or session payloads.

## How it fits together

```text
ATLAS//ICE host                         Home Assistant host
����������������������Ŀ               ������������������������Ŀ
� ATLAS//ICE API       �  read-only    � ATLAS//ICE//BRIDGE     �
� 127.0.0.1:8090       ���������������� custom integration     �
�                     � token + poll   � mDNS discovery +       �
� Bridge :8091         ��������������Ĵ numeric sensor history �
������������������������ local network ��������������������������
```

The bridge-to-ATLAS connection stays on loopback. Home Assistant reaches the Bridge over the LAN. The Bridge requires a separate read token and refuses non-local-network clients.

## Important upstream prerequisite

ATLAS//ICE does not yet issue the separate read-only token requested in [canardu1's feedback on issue #152](https://github.com/canardu1/atlas-ice/issues/152#issuecomment-8216557236). The existing dashboard password can change settings, so this project will not use or store it.

The current documented endpoints are `GET /api/state` and `GET /api/timelapse`. They use HTTP Basic Auth with the dashboard username and password. That password can also change settings, so this project will not use it. The Bridge is prepared for a separate, scoped ATLAS read token and two narrow endpoints: `GET /api/bridge/v1/state` and `GET /api/bridge/v1/timelapse`, authenticated with `Authorization: Bearer <ATLAS_READ_ONLY_TOKEN>`. These are a proposed contract for the upstream addition, not endpoints in the current ATLAS//ICE release.

The proposed state response contains only `now`, `seconds`, `bans`, `ai`, `community`, `stages` and decoy hit counts. The proposed timelapse response contains only the seven-day attack total. The token must not grant access to settings or the full dashboard API. The Bridge applies a second allowlist and drops every other field. `decoys.mazePages` is a plain scalar in the current broad dashboard response, not a decoy counter, so it is intentionally excluded.

The Bridge's own `BRIDGE_TOKEN` is a different secret. Home Assistant stores that token in its config entry and uses it only to read the Bridge's local `/api/v1/state` endpoint.

## Install the Bridge on the ATLAS//ICE host

Install Go 1.23 or newer, then build the service:

```bash
git clone https://github.com/Ben1991/atlas-ice-bridge.git
cd atlas-ice-bridge
go build -o atlas-ice-bridge ./cmd/bridge
sudo install -m 0755 atlas-ice-bridge /usr/local/bin/atlas-ice-bridge
```

Create `/etc/atlas-ice-bridge.env` with a read-only ATLAS token and a separate Bridge token. Use long random values and keep the file readable only by root:

```bash
sudo install -m 0600 /dev/null /etc/atlas-ice-bridge.env
sudoedit /etc/atlas-ice-bridge.env
```

Generate two different secrets with `openssl rand -hex 32` and paste one into each token setting. Tokens shorter than 32 characters are rejected at startup and in the Home Assistant setup flow.

```ini
ATLAS_URL=http://127.0.0.1:8090
ATLAS_READ_ONLY_TOKEN=replace-with-atlas-read-only-token
BRIDGE_TOKEN=replace-with-a-different-random-token
BRIDGE_LISTEN=0.0.0.0:8091
POLL_INTERVAL=15s
```

Create the restricted service account and start the systemd unit:

```bash
sudo useradd --system --no-create-home --shell /usr/sbin/nologin atlas-ice-bridge
sudo install -m 0644 systemd/atlas-ice-bridge.service /etc/systemd/system/atlas-ice-bridge.service
sudo systemctl daemon-reload
sudo systemctl enable --now atlas-ice-bridge
sudo systemctl status atlas-ice-bridge
```

The unit runs as the dedicated `atlas-ice-bridge` user, has no shell, and uses systemd's filesystem and privilege restrictions. For a first local run without systemd, export the same variables and run `go run ./cmd/bridge`.

## Add the Home Assistant integration

Copy `custom_components/atlas_ice_bridge` into the `custom_components` directory of your Home Assistant configuration, then restart Home Assistant. The Bridge advertises `_atlas-ice-bridge._tcp.local.`; Home Assistant opens the integration setup flow and asks for the Bridge token. No host entry is needed when mDNS works.

If the Bridge is not discovered, add **ATLAS//ICE//BRIDGE** from **Settings  Devices & services  Add integration**, then enter the ATLAS host's LAN address, port `8091`, and the Bridge token. Check that the Home Assistant and ATLAS host are on networks that pass mDNS and that the host firewall allows TCP `8091` from the Home Assistant device.

## Local API

`GET http://<atlas-host>:8091/api/v1/state` requires `Authorization: Bearer <BRIDGE_TOKEN>` and returns only:

```json
{
  "updated_at": "2026-12-30T10:00:00Z",
  "now": 0,
  "seconds": 97200,
  "bans": 212,
  "ai": 0,
  "community": 15045,
  "stages": [0, 0, 0],
  "decoys": { "ssh": 18, "redis": 4 },
  "attacks_7d": 22
}
```

`GET /healthz` returns a simple process health check. The bridge only binds to the configured interface, rejects requests from outside loopback/private/link-local ranges, requires its read token for state, and sends `Cache-Control: no-store`.

## Security notes

- Do not put the ATLAS//ICE dashboard password in Home Assistant or the Bridge environment file.
- Keep both tokens separate. Restrict `/etc/atlas-ice-bridge.env` to root and rotate either token if it is exposed.
- The LAN endpoint uses HTTP. The bearer token and counters are visible to anyone able to observe that local segment. Use a trusted LAN or put a TLS reverse proxy in front of the Bridge if the segment is not trusted.
- A private-subnet check is not a firewall. Restrict TCP `8091` to Home Assistant and operator devices in the host firewall.
- The Bridge allowlists only its numeric contract. New upstream fields are ignored by default.

## Failure handling

- A wrong upstream token, unavailable ATLAS process, non-JSON response, missing counter, invalid number or oversized response makes that poll fail. The Bridge does not keep serving an old snapshot as current; `/api/v1/state` returns `503` until an upstream poll succeeds again.
- A wrong Home Assistant Bridge token returns `401`. A request from a public/non-local address returns `403` before any state is served.
- The Home Assistant coordinator marks all sensors unavailable when the Bridge times out, rejects the token, or returns malformed or incomplete data. It retries on its normal polling interval.
- If mDNS is blocked between VLANs, add the Bridge's private IP and port manually. Discovery never carries either token.
- Logs include endpoint/status context for diagnosis, but never log either token or response bodies.

## Checks and API verification

CI runs the Go unit/integration suite with the race detector, `go vet`, a build, Home Assistant Python syntax checks and JSON parsing. The Security workflow runs CodeQL and `govulncheck`; Dependabot checks Go modules and GitHub Actions for updates, and dependency review runs on pull requests.

Run the local checks with:

```bash
go test -race ./...
go vet ./...
go build ./...
python -m compileall -q custom_components
```

After ATLAS//ICE ships the scoped token and Bridge endpoints, run `ATLAS_READ_ONLY_TOKEN=... scripts/check-live-api.sh` on the ATLAS host. That check validates both live responses and prints only a pass/fail summary; it does not print telemetry or the token. Until those upstream endpoints exist, live API verification cannot pass. Go's tests use a local mock server to verify the proposed contract, bearer authentication, field allowlisting, malformed responses, and LAN access checks.

## Project status

The Home Assistant discovery flow and local Bridge API are in place. End-to-end ATLAS polling depends on the scoped read-only token being added to ATLAS//ICE. This repository intentionally does not fall back to the dashboard password. The project is separate from ATLAS//ICE so it can have its own implementation, releases and Home Assistant compatibility cycle; the upstream project is [canardu1/atlas-ice](https://github.com/canardu1/atlas-ice).

