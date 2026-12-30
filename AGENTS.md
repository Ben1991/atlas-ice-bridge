# Repository guidance for coding agents

- Keep the Bridge on the same Ubuntu host as ATLAS//ICE. Its upstream URL must remain loopback-only by default.
- Preserve the read-only boundary: do not use or store the ATLAS dashboard password, and do not expose IP addresses, commands, replay content, live sessions or other private text to Home Assistant.
- Keep the local Bridge API bearer-protected and limited to the documented numeric projection. Fail closed on bad upstream status, malformed data, oversized responses or invalid counters.
- Do not add cloud services, MQTT, containers or new runtime dependencies without a clear user request.
- Update the README and tests when changing installation, configuration, entity names, API shape or error handling. Label upstream-dependent behavior clearly.
- Never place real honeypot telemetry, credentials, tokens or production logs in fixtures, screenshots, commits or tool output.
- Before reporting completion, run `go test -race ./...`, `go vet ./...`, `go build ./...`, `govulncheck ./...`, Python compile/JSON checks, and `bash -n install.sh` where the environment supports them.

