# Working on MuseLink

This file applies to the whole repository. Inspect the working tree first and preserve unrelated changes. Read [README.md](README.md), the relevant part of [the architecture](docs/architecture.md) and [CONTRIBUTING.md](CONTRIBUTING.md) before changing behavior. Use the portable [verification skill](.agents/skills/muselink-verification/SKILL.md) for commands and evidence.

## Owner path

The owner pairs one physical iPhone by USB and starts the Mac daemon. Only the local `start` command and fresh Mac owner authentication can grant temporary control. A network request, normal app launch, login, reconnect or daemon restart must never start or extend a grant.

- Use Swift 6 with complete concurrency checks and the deployment target in [Package.swift](Package.swift). The Mac daemon is the only installed product. Keep physical input and blocking service I/O on the device queue.
- Put protocol-independent checks in `Sources/Shared`. Keep the CLI, owner channel, MCP transports and device drivers separate. Keep simulated peers in tests.
- Write original code, keep repository comments and default documentation in English, and maintain Japanese user guides as `name.ja.md`. Update setup instructions when commands change. Preserve applicable licenses and notices.

## Invariants

1. Require an owner-initiated, time-limited grant bound to one credential and exact app IDs. Never silently relaunch, auto-approve, enumerate apps, accept arbitrary URLs, unlock the phone or proxy arbitrary device services.
2. Before input, check foreground, cancellation, time, protected surfaces, masks, recent visual state and action risk. Require a fresh frame for every interaction with an active target. Apply the same checks to coordinates, element numbers and the entire gesture. Never replay a possibly committed action.
3. Keep images, labels, typed text, pairing material, device IDs, credentials and raw responses out of logs, tests, errors and issues. Use synthetic fixtures. Never commit local configuration, token files or pairing exports.
4. Use the platform's developer tools and isolate version-sensitive protocols behind checked boundaries. Preserve TLS, destination validation and macOS trust checks. Do not change VPN, DNS, proxy settings or unrelated permissions.
5. Only local owner authentication can approve an individual sensitive operation. Both MCP transports must share policy. Revocation, cancellation and expiry must work during approval.

## Verification

Run `make verify` on macOS. Linux can run `make check` with its documented tools. Keep CI on GitHub-hosted runners, with read-only permissions, pinned actions, verified downloads and finite timeouts. Keep accounts, signing, private machines and physical devices out of pull request workflows.

Real pairing, service installation and live input require an explicit owner request and intended device. Never request credentials or device identifiers in chat. Leave device trust, unlock and owner authentication to the owner. Report local checks, simulated peers, physical USB, Wi-Fi and CI separately. State skipped checks and never treat synthetic counts as hardware results.
