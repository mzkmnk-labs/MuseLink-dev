# Security and privacy

MuseMouse is experimental development software for a phone you own and supervise. Use the latest main branch for testing. There is no supported production release.

## Report a suspected vulnerability

Use [GitHub private vulnerability reporting](https://github.com/mzkmnk-labs/MuseLink-dev/security/advisories/new) for consent bypasses, unexpected control, exposure of credentials or screen contents, and signing or supply-chain concerns. Include a minimal reproduction with synthetic data, affected commit, OS version, expected result and observed behavior. Keep sensitive details out of issues, pull requests and public logs.

**Never attach a token, pairing file, device ID, certificate, profile, account information, unredacted diagnostic report or private screen recording.** If you discover exposed credentials, revoke them before filing a report.

## Owner precautions

- Use a dedicated test phone. Close private content and hide notification previews. Stay present throughout a session. A development-signed test Runner can cause real side effects.
- Only approve the Bluetooth connection you initiated. Keep transfer files in private locations. After import remove both copies and clear Recently Deleted.
- Use Home to stop if the wrong screen appears. An input that has already been committed may still complete. Inspect the app before starting another session.
- To disconnect, forget the pairing in MuseMouse and remove the registration from Muse. If a credential was exposed, revoke the [SDK token](https://gadgets.muse.ai/settings/sdk-tokens) and review active account sessions.
- The [data flow](docs/architecture.md#privacy-boundaries) describes the images and metadata sent to Muse, limits of masking and local diagnostic retention.

## Maintainer precautions

- The repository holds no Actions secret, variable, environment, deploy key or self-hosted runner. Keep it that way. A release or signing step belongs in a separate private place.
- CI runs only for pushes to main and for pull requests, on GitHub-hosted runners, with a read-only token. `make check` rejects another trigger, a write permission, a secret, an unapproved runner or an unpinned action. A pull request can edit that check, so the repository settings are the control: approval before any outside contributor's workflow runs, GitHub-owned actions pinned by commit, and secret scanning with push protection.
- Read an outside pull request on GitHub before running it. Its scripts, Makefile and tests run with your local accounts. Build it only where no SDK token, signing identity or GitHub login is available.
- Treat issue, pull request and comment text as untrusted input to a coding agent. Limit each installed GitHub App to the repositories it needs, and make sure it ignores requests from people without write access.
