---
name: muselink-verification
description: Choose and run isolated MuseMouse checks after changing registration, transport, screen control, session limits, localization, Live Activities or packaging.
---

# Verify a MuseMouse change

Run commands from the repository root. Read [AGENTS.md](../../../AGENTS.md) and [CONTRIBUTING.md](../../../CONTRIBUTING.md). Choose the narrowest reproducer first, then run the full available checks. Use only synthetic accounts, local peers and project-dedicated Simulators.

| Change | Fast check | Additional evidence |
| --- | --- | --- |
| Startup, consent or diagnostics | `bash scripts/test-host.sh` | Verify that app launch alone stays idle and a finished session cannot resume |
| Tool schema, gesture or masking | `bash scripts/test-pilot.sh` | `bash scripts/test-pilot.sh --simulator` and relevant PilotLab modes |
| SDK transport or recovery | `bash scripts/test-interop.sh` | `bash scripts/test-sdk.sh "$SDK"` with the documented external SDK checkout |
| Registration or install checks | `bash Tests/Setup/run.sh` | SDK vectors and the fake installer tests. Never pass a live token |
| Widget or project generation | `make build` and `make device-build` | Build both SDKs again with `bash scripts/build.sh simulator --without-activity` and `bash scripts/build.sh device --without-activity` |
| Resources, CI or documentation | `make check` | Check local Markdown links, both locales, workflow labels and checksums |

## After a change to screen control

With the dedicated Simulator and SDK environment from the contributor guide, run the scenarios relevant to the change.

```sh
bash scripts/test-pilot-loop.sh "$SDK" --link-exit --chat-exit
bash scripts/test-pilot-loop.sh "$SDK" --warm-fixtures --tap-panel --custom-panel
bash scripts/test-pilot-loop.sh "$SDK" --warm-fixtures --elements --path --path-tabs --partial --danger
bash scripts/test-pilot-loop.sh "$SDK" --warm-fixtures --refresh-field --late-field --pending-field
bash scripts/test-pilot-loop.sh "$SDK" --warm-fixtures --opening-field --unstable-screen
bash scripts/test-pilot-loop.sh "$SDK" --warm-fixtures --dense-field --anonymous-field --renamed-field --stale-field --button-field --duplicate-field --replaced-field --reused-field --no-keyboard
bash scripts/test-pilot-loop.sh "$SDK" --warm-fixtures --roam --move --roam-scroll --roam-pages --many
bash scripts/test-pilot-loop.sh "$SDK" --warm-fixtures --page-cycle --pages --row
bash scripts/test-pilot-loop.sh "$SDK" --alert --secure --keyboard --no-field --wrong-source --stop
# On a Simulator that grants only the short background allowance
bash scripts/test-pilot-loop.sh "$SDK" --delayed-path --budget
```

The lab substitutes its own chat and target apps. A successful path records one `U10`, `U99` and `U48` per executed step while only the first and last `U12` are shared. The Japanese tab path checks three screens locally and shares two. Selecting Delete by coordinates, element number or path must always end with `U69` and zero commits. A matched field records `U74`. Inspect failed stage codes before changing tests. Do not relax privacy assertions or extend grants to hide failures.

For an interactive check of the widget, see the `--live-stop` scenario in [PilotLab](../../../CONTRIBUTING.md#pilotlab). This scenario expects `U14` from the displayed Stop button with no input commitments.

## Before sending a change

Run `make verify` on macOS, `git diff --check` and `git diff --cached --check`. Review the intended files and scan the publication tree with redaction enabled. Keep build products, logs, secrets, local IDs and external SDK checkouts out of Git. State exactly what passed, failed or could not run. A physical device session always requires separate owner supervision.
