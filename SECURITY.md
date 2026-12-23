# Security and privacy

MuseLink is experimental software for a dedicated phone you own and supervise. There is no supported production release.

## Private reports

Use [private vulnerability reporting](https://github.com/mzkmnk-labs/MuseLink-dev/security/advisories/new) for unintended control, approval bypasses, exposure of credentials or screens, and dependency or build concerns. Include the affected revision, OS versions, a minimal synthetic reproduction and the expected and observed results. Report a suspected exposure privately even if you cannot reproduce it.

Never attach a token, a pairing file, a device ID, a certificate, account information, a raw diagnostic report or a private screen capture. Revoke exposed credentials immediately. End the session, inspect the device and check saved client copies before continuing.

## Owner precautions

- Use only a trusted Mac login and a dedicated test phone. Keep the phone visible and unlocked while supervising. Suppress sensitive notifications. A client can retain the screen, and clipboard updates can sync.
- Issue a separate token for every client. Keep it out of arguments, URLs, source control and chat. Use a short session and the smallest app list. A token cannot approve or start a grant.
- Check each local prompt against the phone. If a prompt is unexpected, decline it and use `muselink stop`. A committed input can finish after a stop. Do not retry an uncertain input.
- Revoke a lost token with `muselink token revoke NAME`. Delete client copies. To withdraw device trust, also unpair in Device Hub. Removing the login job does not revoke credentials or erase the pairing.
- Keep HTTP on loopback unless you explicitly need a trusted private network and can provision TLS. Do not expose it through a proxy, tunnel or public port.
- See [privacy boundaries](docs/architecture.md#privacy-boundaries) for the limits of masking, audit retention and the trusted Mac components.

## Maintainer precautions

Use hosted, read-only CI with pinned actions, verified downloads and timeouts. Keep secrets, private machines, signing, physical phones and personal accounts out of pull request workflows. Review outside changes before running scripts. Repository settings must enforce review and secret protection independently of checks in the repository.
