## What changed

<!-- Describe the user-visible change and why it is needed. -->

## Verification

- [ ] `go test -race ./...`
- [ ] `go vet ./...`
- [ ] `go build ./...`
- [ ] `govulncheck ./...`
- [ ] Home Assistant Python and JSON checks
- [ ] `bash -n install.sh` when the installer changed
- [ ] Documentation updated where needed

## Security and privacy

- [ ] No dashboard password, tokens, real attacker addresses, commands, session data or production logs were added.
- [ ] The change preserves the loopback upstream and read-only numeric projection.
- [ ] Error handling fails closed and does not serve stale telemetry as current.

<!-- If a check could not be run, explain why. -->

