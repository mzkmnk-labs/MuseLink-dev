# Contributing to MuseMouse

Begin with [the architecture](docs/architecture.md) and [AGENTS.md](AGENTS.md). Keep changes small enough to test on a dedicated Simulator or local peer. For a behavior change include an example, the failure it addresses and the verification results. For suspected security issues use [private reporting](SECURITY.md).

MuseMouse keeps the original MuseLink bundle IDs, build settings, Runner keys and pairing file location for compatibility. The dedicated Simulator name prefix remains `MuseLink`.

## Toolchain

Use a Mac with Xcode 27, Swift 6, Python 3.9 or later, XcodeGen and ShellCheck. Set the active developer directory to the full Xcode installation. The project uses Apple frameworks and generates its Xcode project from YAML. The CI workflow pins the XcodeGen version and download checksum.

```sh
brew install xcodegen shellcheck
make verify
```

`make verify` audits the public source, runs fast offline tests, builds for the Simulator and compiles the unsigned iPhone products. It verifies the host, widget and Runner packaging. It does not create a Simulator, sign with an Apple account or connect to a physical phone. Generate a project for editing with `make generate`. Save changes in the source files and project specs.

| Command | Scope |
| --- | --- |
| `make check` | Public-tree scan, localization parity, ShellCheck and plist validation |
| `make test` | Consent, logs, controls, loopback, Swift transport, setup utility and fake installer |
| `make build` | Simulator products |
| `make device-build` | Unsigned iPhone products |
| `bash scripts/build.sh simulator --without-activity` | Simulator products without the widget |
| `bash scripts/build.sh device --without-activity` | Unsigned iPhone products without the widget |
| `make icon` | Optional [3D cursor and icon rendering](Artwork/README.md) with Blender and ImageMagick |

On Linux, run `python3 -B scripts/check-public.py` and `shellcheck scripts/*.sh Tests/Setup/*.sh`. The Swift and packaging checks require Apple's SDKs. Run builds in sequence as they regenerate the same project.

## Check the official protocol

These optional checks use a separate checkout of the [Muse Gadget SDK](https://github.com/meta/muse-gadget-sdk). Put it and the virtual environment outside this repository. The commands below download dependencies. Subsequent tests work offline. Use Python 3.11 or newer for this environment.

```sh
LAB="$(mktemp -d)"
export SDK="$LAB/muse-gadget-sdk"
git clone --filter=blob:none https://github.com/meta/muse-gadget-sdk.git "$SDK"
git -C "$SDK" checkout --detach cc3091e9c687fe4e5ea440827d4587252b73efd1
python3 -m venv "$LAB/venv"
source "$LAB/venv/bin/activate"
python3 -m pip install cryptography 'websockets>=15'
bash scripts/test-sdk.sh "$SDK"
```

The tests load the SDK's published pairing and VM selection vectors. They exercise single-app and multi-app tools, transport frames, startup recovery and post-upgrade behavior with synthetic data over pipes or loopback. No Muse account, Bluetooth session or token is needed.

## Run on a dedicated Simulator

Use `xcrun simctl list runtimes` and `xcrun simctl list devicetypes` to choose an installed iOS 27 runtime and an iPhone. The example uses the newest compatible runtime. Choose a new name starting with `MuseLink` for each worktree. Never reuse another project's Simulator.

```sh
export MUSELINK_TEST_SIMULATOR="$(xcrun simctl create 'MuseLink Local' com.apple.CoreSimulator.SimDeviceType.iPhone-16)"
xcrun simctl boot "$MUSELINK_TEST_SIMULATOR"
xcrun simctl bootstatus "$MUSELINK_TEST_SIMULATOR" -b
make run
bash scripts/test-pilot.sh --simulator
```

`make run` installs both development products and opens the host. A normal launch is idle. The optional Simulator checks exercise real image masking and Vision OCR. Use an iPhone for owner-approved live integration.

### PilotLab

Run `bash scripts/test-pilot-loop.sh --finish-lifecycle` on the dedicated Simulator to test shutdown without an SDK checkout. The local peer blocks a write until the host closes it, drops replies after a screen and before the first screen, then finishes normally. Each launch must start without a frame, reject further reads after accepting the finish and leave no pending work or interrupted wait notice.

Keep the virtual environment and `SDK` from the protocol checks active. PilotLab builds a Simulator-only host, Runner, board, writer and chat. It substitutes a local SDK peer for the Muse service and limits app selection to these fixtures. A separate Vision process reads returned JPEGs. The tests never require your pairing file or private apps.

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
# Optional interactive check, run separately on a Dynamic Island Simulator
bash scripts/test-pilot-loop.sh "$SDK" --live-stop
xcrun simctl shutdown "$MUSELINK_TEST_SIMULATOR"
```

The `--path-tabs` case opens a test tab bar and follows two Japanese labels in one call. The `--danger` case starts three sessions to check that a simulated Delete button stays untouched through coordinates, an element number and a path.

In a single-app session, `--keyboard` must withhold the first image and all hints even for a non-secure editor. The field cases check Japanese input against the rendered image and the Runner's readback. `--dense-field` requires the size fallback before the first screen. `--anonymous-field` and `--renamed-field` move a search field before the keyboard appears. `--stale-field` changes the screen before typing and requires a fresh decision. `--pending-field` submits duplicate requests and verifies exactly one app activation, one tap and one text entry.

`--duplicate-field` requires a coordinate tap on a field with a duplicate identifier to stop before commitment. `--button-field`, `--replaced-field`, `--reused-field` and `--no-keyboard` require the Runner to reject text without a second input, even if a replacement control reuses the original role and identifier. `--custom-panel` presents a docked input view without a keyboard role. Its refresh must stop with `U89` and no image payload.

`--link-exit` leaves the host after the peer receives registration but before it replies. Expect `M30` then `U25`, with no ready signal, frame or input. `--chat-exit` exercises the later loss of the chat app.

`--tap-panel` opens an unverified input panel with one element tap. Expect `U48`, `M55`, `U89`, `U23`, `U29` and only the initial image. The peer must get an unknown outcome with no image or local failure details. The delayed `--custom-panel` must also withhold the image on refresh.

`--opening-field` covers a dense screen during activation. The first shared image must show the uncovered field and the input must match. In `--unstable-screen` the cover keeps moving. Expect `U91` followed by `U23`, with no shared image or input.

The `--page-cycle` case uses a paged SwiftUI view. It checks every image in three round trips, including a pair with an explicit center and distance. A return from XCTest alone does not count as a page change. The `--row` case checks that a swipe reveals a list action and leaves it untouched.

To measure latency, run `bash scripts/test-pilot-loop.sh "$SDK" --delayed-path --budget --tabs --cold-tabs`. Both `--delayed-path` and `--cold-tabs` start a stopped test app and wait 10.5 seconds after receiving its first image. The path checks the intermediate screen locally. The individual taps in `--cold-tabs` wait another 6.5 seconds after receiving the second image. This stress test fails if a slow launch leaves too little time to reach the last tab. Compare it with `--tabs`, which prelaunches the same fixture. Separately, `--budget` requires the short iOS allowance and expects a time-limit reply with no second input.

For a display-only check, open the Lock Screen and expanded Dynamic Island previews in [SessionWidget.swift](Live/SessionWidget.swift). Switch between the working, waiting and expired fixtures in English and Japanese. Check that the shorter countdown and Stop appear while waiting. These previews do not exercise the stop intent or start a session.

Keep the selected Simulator idle during automated scenarios. For the separate `--live-stop` scenario, enable Live Activities and leave the synthetic Board visible. When the terminal asks, expand the Dynamic Island and tap **Stop**. This case expects the short background allowance and the custom Live Activity. It checks for a stop before any input. If iOS grants the system-managed progress display instead, test its cancellation separately.

Warm fixtures prelaunch only test apps to separate cold startup cost from a short background grant. Omit that flag to measure cold launches. The optional `--home` and `--stale` scenarios require the `axe` Simulator CLI. A result with a local peer establishes the tested UI behavior only. It cannot confirm a real Muse request, provisioning, Bluetooth registration or system Live Activity presentation.

## Send a change

- Use synthetic inputs and include a regression test. Keep setup and privacy documentation accurate in both languages.
- Run the relevant checks from the [verification guide](.agents/skills/muselink-verification/SKILL.md), then `make verify`. Report any checks skipped.
- Inspect the staged files and run `git diff --cached --check`. Never contribute local credentials, identifiers, logs, screenshots of personal data, generated projects or signing products.
- Keep CI on standard GitHub-hosted runners with read-only permissions, started only by a push or a pull request. Pin external actions by commit and verify binary checksums. Secrets, signing and owner sessions stay outside CI.
- Submit code you have the right to distribute under [Apache-2.0](LICENSE). Record applicable third-party notices and the changes made to adapted files.
