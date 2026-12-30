# Security policy

## Reporting a vulnerability

Please do not report exploitable security issues in a public GitHub issue. Use GitHub's private vulnerability reporting for this repository when it is available: <https://github.com/Ben1991/atlas-ice-bridge/security/advisories/new>. Include the affected version or commit, the impact, and concise reproduction steps. Do not include real attacker addresses, dashboard credentials, tokens, shell transcripts, or production logs.

If private vulnerability reporting is unavailable, contact the repository owner privately through GitHub and ask for a secure reporting route. Please do not publish exploit details until there has been a reasonable opportunity to investigate and release a fix.

## Scope

This policy covers the Bridge service, the Home Assistant integration, the installer, and this repository's workflows. ATLAS//ICE itself is maintained separately; report an upstream ATLAS//ICE issue to [canardu1/atlas-ice](https://github.com/canardu1/atlas-ice).

The Bridge is designed for a trusted local network. It uses a dedicated read-only ATLAS token, loopback polling on the ATLAS host, and a numeric field allowlist. Home Assistant access can use a separate user-chosen Basic Auth password; leaving it empty disables authentication for local-network clients. The HTTP LAN endpoint is not encrypted by itself, so use a trusted network or a TLS reverse proxy where LAN traffic is not trusted.

## Supported versions

Security fixes are made against the latest code on `main`. There are no tagged stable releases yet.

## Safe testing

Use the mock API tests and locally generated credentials. Never test with the ATLAS dashboard password or publish real honeypot data. The Bridge must not fall back to dashboard credentials if the read-only API is unavailable.

