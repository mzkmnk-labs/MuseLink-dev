# MuseLink

[日本語](README.ja.md) · [Setup and usage](docs/setup.md) · [Safety and architecture](docs/architecture.md) · [Contributing](CONTRIBUTING.md)

MuseLink runs on a Mac and lets a supervised MCP client operate one paired iPhone. It uses the Mac's developer services over USB or Wi-Fi. There is no iPhone installation, signing step or cloud relay.

**Device support is experimental.** Development targets macOS 27, Xcode 27 and a physical iPhone running iOS 27 in portrait. The accessibility and HID wire formats are version-sensitive. The offline suite exercises simulated developer services. Operation on hardware and continuity after physically removing a cable still require a supervised run.

## First session

Finish Xcode setup, connect one dedicated iPhone by USB, unlock it and accept the trust prompt. Follow the [pairing instructions](docs/setup.md#pair-the-phone) to enable Developer Mode.

```sh
make build
export PATH="$PWD/.build/release:$PATH"
muselink pair
muselink doctor
muselink daemon
```

Keep that terminal running. In another terminal from this checkout, create a private token file, choose the allowed apps and authenticate on the Mac.

```sh
export PATH="$PWD/.build/release:$PATH"
muselink token issue desk --out "$HOME/.muselink/desk.token"
muselink start desk --allow com.apple.calculator,com.apple.mobiletimer,com.apple.Maps --seconds 600
```

Configure the MCP client to launch `muselink stdio --token-file` with the absolute path of that file. The [setup guide](docs/setup.md) includes login service installation, private HTTP, MCP arguments and the ten-round device check. Use `launch_app` first. The response contains a masked screenshot, an element tree and a frame ID for the next input.

**Stay with the unlocked phone.** Sending, paying, deleting, swiping and unrecognized actions pause for a separate Mac authentication. Text entry replaces the phone clipboard and focused field. A connected client can see sensitive screen content. Use dedicated test data.

```sh
muselink stop
muselink token revoke desk
```

A token alone never starts a session. The daemon can remain running after control ends. See [Security](SECURITY.md) for trust boundaries and private reporting.

## Offline verification

```sh
make verify
```

This builds the Mac executable and tests the CLI, both MCP transports, authorization, simulated device services and recovery. It requires no token, pairing or device. See [the verification guide](.agents/skills/muselink-verification/SKILL.md) for scope.

Licensed under the [Apache License 2.0](LICENSE).
