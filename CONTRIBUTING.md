# Contributing

Thanks for helping improve ATLAS//ICE//BRIDGE. The project is intentionally small: it runs beside ATLAS//ICE on the same Ubuntu host, reads a scoped numeric API over loopback, and exposes only those counters to Home Assistant on the local network.

## Before opening a change

Check whether the change fits that scope. Keep attacker addresses, commands, replays, live shell sessions and other private or untrusted text out of the Bridge contract and Home Assistant history. Do not add a fallback to the dashboard username or password. Changes to the upstream token or endpoint contract belong in [ATLAS//ICE issue #152](https://github.com/canardu1/atlas-ice/issues/152) and should be coordinated with the upstream maintainer.

For significant changes, open an issue first so the API contract, privacy impact and Home Assistant behavior can be discussed before implementation.

## Development setup

Use Go 1.26 or newer and Python 3.12. Clone the repository, then run:

```bash
go test -race ./...
go vet ./...
go build ./...
go install golang.org/x/vuln/cmd/govulncheck@latest
govulncheck ./...
python -m compileall -q custom_components
python -c "import json, pathlib; [json.loads(p.read_text(encoding='utf-8')) for p in pathlib.Path('custom_components').rglob('*.json')]"
bash -n install.sh
```

The Go tests use a local mock server. Live ATLAS verification requires the scoped token and endpoints from the upstream project; never substitute dashboard credentials. The optional live check is `scripts/check-live-api.sh`.

## Pull requests

Keep each pull request focused. Describe the user-visible change, the reason for it, and the checks you ran. Include tests for new API parsing, authentication, configuration or failure behavior. Update the README when setup, entity names, API behavior or security expectations change.

Before submitting, check that:

- secrets, private addresses and real honeypot records are absent from code, fixtures, logs and screenshots;
- Go errors fail closed and do not expose stale telemetry as current;
- Home Assistant entities remain numeric, have appropriate units and state classes, and become unavailable on invalid data;
- the installer does not overwrite unrelated service configuration or weaken file permissions;
- documentation says whether a behavior is implemented or still depends on ATLAS//ICE.

The recommended `main` branch rules and repository security settings are documented in [docs/REPOSITORY_RULES.md](docs/REPOSITORY_RULES.md).

## Code style

Use `gofmt` for Go files. Keep Python compatible with the project's Home Assistant target, use the standard library where possible, and avoid new runtime dependencies unless they solve a clear need. Prefer explicit validation and small changes over broad refactoring.

