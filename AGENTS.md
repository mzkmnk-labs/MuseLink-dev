# Working on MuseMouse

This file applies to the whole repository. It is written for humans and coding agents. Read [README.md](README.md), the relevant part of [the architecture](docs/architecture.md) and [CONTRIBUTING.md](CONTRIBUTING.md) before changing behavior. Use the portable [verification skill](.agents/skills/muselink-verification/SKILL.md) for commands and expected evidence. It is plain Markdown and does not require an agent framework.

## Start with the user's path

The owner opens MusePilot-Runner. After a one-time opt-in, MuseMouse connects and opens Muse. The owner asks Muse to use their phone. Keep the Runner as the only session entry point. Each launch can start at most one session. An ordinary app launch, file import, notification, activity or network request must never start a session.

- Use Swift 6, complete concurrency checking, iPhone portrait and the deployment target in `project-core.yml`. XcodeGen owns `MuseMouse.xcodeproj`. Change `project-core.yml` for shared products or `project.yml` for the optional activity.
- Keep UIKit, ActivityKit and XCTest UI access on the appropriate actor. Keep user interaction responsive. The app, widget and test process have distinct lifetimes.
- Place protocol-independent rules in `Sources/Shared`. The Runner independently checks every real input. Muse registration, account state and networking belong only to the host. The Mac helper handles one-time registration.
- Keep the repository, comments and default documentation in English. Maintain the English and Japanese app and widget strings together. Translate user guides as `name.ja.md`. Update linked setup instructions alongside any changed command.
- Preserve the license and origin notices for included or adapted code. When updating the SDK baseline, verify both registration and transport against the same external checkout, then update notices and reproduction instructions.

## Invariants

1. Require an owner-initiated, time-limited session and a fresh frame for every input. No silent relaunch, auto-approval, app enumeration, arbitrary URL handler or persistent control listener.
2. Check the expected foreground app, cancellation, mask, protected surfaces, recent visual state, action risk and time budget before commitment. An input with unknown outcome must not be replayed. Apply the same checks to coordinates, element numbers and every step in a path.
3. Keep images, labels, typed text, pairing data, device IDs and raw server responses out of logs, activity content, test output, crash messages and issues. Tests use synthetic fixtures. Never add a service token, profile, pairing export or personal configuration to this repository.
4. Use documented Apple frameworks and the official Muse Gadget SDK protocol. Preserve service restrictions, TLS validation and destination checks. Do not change system VPN, DNS or proxy settings, request unrelated permissions or keep the phone awake with unrelated background modes.
5. A widget may stop only the session that created it. Keep the no-widget configuration buildable. Neither a stale stop nor the return to foreground may create a grant.

## Safe verification

- Inspect the working tree first. Keep unrelated local changes intact.
- Use `make verify` on a Mac with Xcode 27, XcodeGen, Python 3 and ShellCheck. Linux can run `python3 -B scripts/check-public.py` and ShellCheck. Report skipped checks explicitly.
- For a Simulator, select only a dedicated, booted device whose name begins with `MuseLink`. Pass its ID in `MUSELINK_TEST_SIMULATOR`. Never erase or reuse unrelated devices. Shut down the Simulator you started when finished.
- Routine tests must run without credentials. Keep CI on GitHub-hosted runners, read-only permissions, SHA-pinned actions, verified downloads and finite timeouts. Never put signing, Bluetooth, private machines, user accounts or physical devices into a pull request workflow.
- Physical signing, installation and live registration require an explicit owner request and intended device. Do not ask anyone to paste a token into chat. Leave the actual consent and supervised phone session to the owner.
- Report local checks, SDK interoperability, Simulator behavior, unsigned device compilation, signed device behavior and CI separately. A simulated peer cannot validate the live service.
