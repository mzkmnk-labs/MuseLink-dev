# Setup and usage

[日本語](setup.ja.md) · [Overview](../README.md) · [Architecture](architecture.md)

Use a dedicated unlocked iPhone with test data. Keep it in sight. A client can see the allowed app's screen and may send it to its own provider. Never enter passwords, payment information or personal messages through the client.

## Prepare the Mac

Use macOS 27 and Xcode 27 with the Swift 6 toolchain. Open Xcode once and finish component installation. The Mac account needs working device-owner authentication, such as Touch ID or a login password. Use a normal graphical login. Do not run the daemon as root.

```sh
make build
export PATH="$PWD/.build/release:$PATH"
```

Commands below assume `muselink` is on the current shell's path. Use an absolute executable path for a client launched elsewhere. The daemon and CLI share `~/.muselink`. The directory must belong to you and have mode `0700`. Files that hold credentials must have mode `0600`.

## Pair the phone

1. Connect exactly one intended iOS 27 iPhone by USB. Unlock it, accept Trust on the phone and complete pairing in [Device Hub](https://developer.apple.com/documentation/xcode/managing-your-simulated-and-physical-devices-in-device-hub) if prompted.
2. Run `muselink pair`. It checks the wired device, requests pairing when needed, and saves a digest of the selected CoreDevice identifier. Pairing material stays with macOS. To change devices, stop the session first and repeat pairing.
3. Enable [Developer Mode](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device) in Settings → Privacy & Security on the iPhone. Complete the restart, confirm and manually unlock it. Keep it in portrait.
4. Run the diagnostic. It reports developer tool readiness, daemon status, local authentication, wired count, selected route and lock checks without printing device identifiers. An idle daemon can be stopped at this point. Accessibility and HID open only after a local session grant.

```sh
muselink pair
muselink doctor
```

For Wi-Fi, put both devices on the same trusted IPv6-capable Wi-Fi network. Check that the phone appears in Device Hub when unplugged. Network discovery and the paired connection are managed by macOS. MuseLink only reopens channels to the selected phone. The HTTP interface below is independent of how the Mac reaches the iPhone.

## Run one daemon

Choose **one** mode. In the foreground, leave this process running and use another terminal for owner commands. By default only a same-user Unix socket is open.

```sh
muselink daemon
```

For automatic startup in the graphical login session, stop any foreground daemon and run the following from the checkout. Installation copies the release binary and loads a per-user login job. Installing again replaces that job, ending any active grant. No session survives a process restart.

```sh
bash scripts/service.sh install
export PATH="$HOME/.muselink/bin:$PATH"
muselink doctor
```

The optional `render` subcommand prints the property list without installing anything. `bash scripts/service.sh remove` unloads the job and removes the installed executable. It keeps the binding, token registry, token files and audit records. Revoke tokens before removing the service.

## Grant and stop control

Issue a token with a descriptive, non-sensitive name. The output path must be new. The server persists only the token digest. Give that one token to the intended client through its private credential mechanism.

```sh
muselink token issue desk --out "$HOME/.muselink/desk.token"
muselink token list
muselink start desk --allow com.apple.calculator,com.apple.mobiletimer,com.apple.Maps --seconds 600
```

Review the name, app list and duration in the Mac prompt. Only approve your own request. A grant lasts 10–1800 seconds, with a default of 600. It is bound to one token and up to 12 exact bundle IDs. Only one grant may be active. Start is a local command. Neither an MCP connection nor an app launch can grant control.

Watch the phone during input. Check the app and location before approving an action. An unexpected prompt, a screen change or a request to hide the screen is a reason to stop. To end control immediately, use the local stop command or lock the phone. Revoke a token to close its transports, cancel its pending approvals and end its grant. Delete saved copies separately.

```sh
muselink stop
muselink token revoke desk
```

## Configure MCP

**stdio.** Choose the absolute path to the built or installed `muselink` executable. Set its arguments to `stdio`, `--token-file` and the absolute token file path as separate arguments. Do not rely on shell expansion in client configuration. The executable also accepts `MUSELINK_TOKEN` from a secure environment when the file flag is absent. Never put the token itself in arguments, URLs or chat.

```sh
muselink stdio --token-file "$HOME/.muselink/desk.token"
```

**Streamable HTTP.** To enable the endpoint, replace the daemon command above with one of the following. The login installer accepts the same flags after `install`. The default port is 8765.

```sh
muselink daemon --http 127.0.0.1 --port 8765
```

Configure the client for `http://127.0.0.1:8765/mcp`. Send a bearer token in the Authorization header on every request. Use an HTTP/1.1 JSON POST with Content-Length, an exact Host including port, and no browser Origin or proxy headers. Each request gets one JSON response or a 202 for notifications. GET streaming is disabled. The server accepts MCP initialization through 2025-11-25 and per-request metadata for 2026-07-28.

**Private LAN.** Choose a literal address assigned to the Mac from RFC 1918 IPv4 or IPv6 ULA. Install a unique server identity in the owner's Keychain with a private key, a certificate valid for the chosen IP address and a chain trusted by the client. Supply its Keychain label and use HTTPS. Do not disable certificate verification. The two variables below denote your own local configuration.

```sh
muselink daemon --http "$LAN_IP" --port 8765 --identity "$IDENTITY_LABEL"
```

The listener validates the local address and the source of every connection. Only loopback permits cleartext. Wildcards, hostnames, public, link-local and shared address space are excluded. Keep the endpoint off port forwarding, tunnels and reverse proxies.

## Use the tools

Call `device_status` to check the route, remaining seconds and session. Start with `launch_app`. A successful screen response includes a masked JPEG and structured content with `app`, `frame`, screen dimensions, `can_type` and `elements`. The latter is a flattened tree. Each entry has a one-based `element`, a nullable `parent` and a center in screen points from the top left. A null parent marks a visible root. Element numbers expire with the frame.

| Tool | Arguments | Effect |
| --- | --- | --- |
| `device_status` | none | Shows readiness and `usb`, `wifi` or `offline` |
| `launch_app` | `app`, then `frame` after the first launch | Activates one allowed bundle ID |
| `screen` | none | Gets the current foreground target and a new frame |
| `tap_element` | `frame`, `element` | Taps the center after a fresh hit test |
| `tap` | `frame`, `x`, `y` | Taps a checked coordinate |
| `swipe` | `frame`, `x`, `y`, `to_x`, `to_y`, optional `duration_ms` | Requests a single 100–1200 ms path |
| `type_text` | `frame`, `text` | Replaces the focused ordinary field and verifies the value |
| `wait` | `milliseconds` | Waits 1–10000 ms, then captures a new frame |

Use the latest returned `frame` for one input within 40 seconds. If the connection changes, wait for readiness and call `screen` again. After `stale`, inspect a new screen before making another decision. Never replay an uncertain gesture.

For Maps, launch `com.apple.Maps`, inspect the visible search field, tap its element number and check `can_type`. If needed, wait for focus. Call `type_text` with `東京駅`. **Typing overwrites the iPhone clipboard**, selects the current field and pastes one line of up to 256 characters and 1024 UTF-8 bytes. The input may be available to other apps or synced clipboards. No Return key is sent. Require `verification` to be `matched`. A `different` or `unavailable` result sets `isError` and can follow a committed input. Inspect the field manually. A paste permission prompt may require owner intervention.

## Supervised ten-round check

Use a freshly authorized session with the three app IDs above, a private token file, an empty calculator and a Maps search field ready for testing. Dismiss onboarding and permission prompts yourself before starting. Use `--seconds 1800` for a longer run. Do not allow the phone to lock. Start on USB for the handoff check.

```sh
python3 -B scripts/exercise.py --binary "$(command -v muselink)" --token-file "$HOME/.muselink/desk.token" --handoff
```

Disconnect the cable after round five when prompted and press Return. Omit `--handoff` for a single-route run. The script checks Calculator display changes, a selected Clock tab, Maps focus and two successive readbacks ending in `東京駅`. It alternates element and coordinate taps, counts each stage out of ten and requires the same grant throughout. Record complete rounds, per-stage counts and whether Wi-Fi was observed. Success requires at least nine complete rounds. A change of grant, uncertain input or failed handoff stops the run. Failures include the round, stage and a fixed error code. No screen content is printed. The script never starts or renews a session.

## Troubleshooting

| Result | Safe response |
| --- | --- |
| `developer_tools_unavailable` or setup warning | Finish Xcode component setup. Check the installed [command-line tools](https://developer.apple.com/documentation/xcode/interacting-with-devices-using-the-command-line). |
| `pairing_required`, `connect_one_usb_iphone` | Reconnect only the intended iPhone, trust it and run `pair`. |
| `locked`, `lock_unknown`, `owner_required` | Unlock manually and check local Mac authentication. Start again only when ready. |
| `approval_timeout` | The 25-second Mac prompt expired. A new grant request needs fresh authentication. |
| `timeout` at startup | Check the last failed phase in the local audit. `usage_assertion` covers connection readiness, `ax_*` accessibility and `hid_*` input services. Check the Xcode components and the device connection. |
| `disconnected` | Check Device Hub. An existing grant can reconnect while time remains. Refresh the screen afterwards. |
| `service_unavailable`, `protocol_mismatch`, `accessibility`, `hid` | Check Developer Mode, developer components and OS versions. An unavailable or incompatible service stops input. |
| `foreground`, `protected_screen`, `outcome_unknown` | Inspect the phone. The grant ends. Do not repeat the previous operation. |
| `unauthorized`, `session_required` | Check the token name, expiry and local grant. Revoked tokens cannot be reused. |
| `tls_identity`, `network` | Check the exact IP, identity label, private-key access and port. |
