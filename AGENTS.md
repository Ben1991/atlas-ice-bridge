# Repository guidance for coding agents

- Keep the Bridge on the same Ubuntu host as ATLAS//ICE. Its upstream URL must remain loopback-only by default.
- Preserve the read-only boundary: do not use or store the ATLAS dashboard password, and do not expose IP addresses, commands, replay content, live sessions or other private text to Home Assistant.
- Keep the local Bridge API limited to the documented numeric projection. If `BRIDGE_PASSWORD` is empty, the API is unauthenticated but restricted to loopback/private/link-local clients; if set, require HTTP Basic Auth and compare the password in constant time. Never serve stale telemetry as current after a bad upstream status, malformed data, oversized response or invalid counter. Preserve a safe status and last-success heartbeat so Home Assistant can surface failures.
- Do not add cloud services, MQTT, containers or new runtime dependencies without a clear user request.
- Update the README and tests when changing installation, configuration, entity names, API shape or error handling. Label upstream-dependent behavior clearly.
- Never place real honeypot telemetry, credentials, tokens or production logs in fixtures, screenshots, commits or tool output.
- Before reporting completion, run `go test -race ./...`, `go vet ./...`, `go build ./...`, `govulncheck ./...`, Python compile/JSON checks, and `bash -n install.sh` where the environment supports them.

