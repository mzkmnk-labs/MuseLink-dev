# Security and privacy

MuseLink is experimental development software for a phone you own and supervise. Use the latest main branch for testing. There is no supported production release.

## Report a suspected vulnerability

Use [GitHub private vulnerability reporting](https://github.com/mzkmnk-labs/MuseLink-dev/security/advisories/new) for consent bypasses, unexpected control, exposure of credentials or screen contents, and signing or supply-chain concerns. Include a minimal reproduction with synthetic data, affected commit, OS version, expected result and observed behavior. Keep sensitive details out of issues, pull requests and public logs.

**Never attach a token, pairing file, device ID, certificate, profile, account information, unredacted diagnostic report or private screen recording.** If you discover exposed credentials, revoke them before filing a report.

## Owner precautions

- Use a dedicated test phone. Close private content and hide notification previews. Stay present throughout a session. A development-signed test Runner can cause real side effects.
- Only approve the Bluetooth connection you initiated. Keep transfer files in private locations. After import remove both copies and clear Recently Deleted.
- Use Home to stop if the wrong screen appears. An input that has already been committed may still complete. Inspect the app before starting another session.
- To disconnect, forget the pairing in MuseLink and remove the registration from Muse. If a credential was exposed, revoke the [SDK token](https://gadgets.muse.ai/settings/sdk-tokens) and review active account sessions.
- The [data flow](docs/architecture.md#privacy-boundaries) describes the images and metadata sent to Muse, limits of masking and local diagnostic retention.
