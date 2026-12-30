# GitHub repository rules

These are the repository settings for `main`. Apply them in **Settings  Rules  Rulesets** so direct pushes, force pushes and branch deletion are blocked, including for administrators.

## `main` branch ruleset

- Target branch: `main`.
- Require a pull request before merging. Set required approvals to `0` so a single maintainer can merge their own reviewed change after CI passes; add a human approval when another maintainer is available.
- Require all conversations to be resolved.
- Require these status checks: `Go checks`, `Home Assistant integration checks`, `CodeQL Go`, `CodeQL Python`, and `Go vulnerability check`.
- Require branches to be up to date before merging.
- Block force pushes and branch deletion.
- Do not add a bypass actor for routine administration.

`Dependency review` runs on pull requests and reports dependency changes separately. It can be added as a required check after confirming the check appears reliably on every pull request.

## Security features

In **Settings  Advanced Security**, enable Dependabot alerts and security updates, secret scanning and push protection, and private vulnerability reporting where available. `.github/dependabot.yml` already schedules weekly Go module and GitHub Actions updates.

## Current limitation

These settings must be applied in GitHub's repository settings; files in the repository cannot enforce branch protection. The GitHub settings interface was unavailable in the current session, so this ruleset still needs to be applied by an account with repository administration access.

