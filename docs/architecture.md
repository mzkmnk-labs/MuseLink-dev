# MuseLink architecture

[Setup and usage](setup.md) · [日本語の使い方](setup.ja.md) · [Security policy](../SECURITY.md)

The Mac process owns one temporary control grant and the developer channels for one paired iPhone. No companion app, app enumeration, URL dispatch, unlock operation or unrestricted service proxy is part of the interface.

## Entry points

| Boundary | Authority | Implementation |
| --- | --- | --- |
| Local CLI | Choose a phone, issue or revoke a named token, request a grant, stop, diagnose | [Entry](../Sources/Daemon/Entry.swift) and [local socket](../Sources/Daemon/LocalSocket.swift) |
| Mac owner | Authenticate a grant or one specific pending action | [Local authentication](../Sources/Daemon/Owner.swift) |
| MCP client | Use the eight tools during its own grant | [Tool schemas](../Sources/MCP/Tools.swift) and [dispatcher](../Sources/MCP/RPC.swift) |
| Device queue | Activate, capture, inspect and apply one validated input | [Device driver](../Sources/CoreDevice/DevicePhone.swift) |
| Shared policy | Check targets, masks, input risk, focus and freshness | [Safety](../Sources/Shared/Safety.swift) |

A per-user daemon lock prevents a second process from taking the control socket. The daemon checks directory and file ownership, file mode and Unix peer credentials. The first socket message fixes the connection as one owner request or a token-authenticated MCP stream. An attached stream cannot switch protocols. The stdio command relays line-delimited JSON and watches the socket even with idle stdin.

The optional [HTTP server](../Sources/MCP/HTTP.swift) serves a bounded, stateless POST per connection. It checks both endpoints, denies proxies and browser origins, verifies the literal Host and checks framing before accepting the body. Non-loopback binds require a Keychain TLS identity. Each request reauthenticates. The daemon rejects duplicate header names, extra bodies, ambiguous lengths, compressed requests and mismatched MCP routing metadata. HTTP and stdio enter the same dispatcher. Neither exposes the owner commands.

## Grants and decisions

1. `pair` selects a single wired physical iPhone. macOS handles trust and stores pairing secrets. The daemon uses a local digest to pin subsequent connections.
2. `start` specifies an existing credential, exact bundle IDs and a duration. LocalAuthentication asks the Mac owner to review those choices. A new authentication context is created each time with biometric reuse disabled. Only one grant or grant attempt may exist at a time. Private system surfaces are excluded.
3. The [supervisor](../Sources/Daemon/Supervisor.swift) starts a monotonic deadline and checks the selected phone. It monitors the route during idle time. Failed connections back off up to ten seconds. A new connection increments the generation, invalidates old frames and retains only the existing grant, target and deadline.
4. The first activation can only open an explicitly authorized app. Later activations and all input require a current, single-use frame. The [session](../Sources/Daemon/Session.swift) serializes actions, consumes the frame, validates the full proposed gesture or field, and pauses for a local prompt as needed. A simultaneous input gets `busy`.
5. Labels, hints, identifiers, traits and geometry inform risk checks. Send, payment and deletion terms include English and Japanese variants. All swipes and unknown actions require approval. The initial grant covers a narrow set of calculator digits, clock tabs and Maps search actions. A label can be misleading. The owner must inspect the real screen.
6. The prompt describes the app, action, location when applicable and effect category. It has a 25-second limit. Approval resumes exactly that suspended request. There is no reusable approval ID or client confirmation tool. After the prompt, the daemon checks cancellation, authorization, remaining time, a new tree, visual samples and the transport generation again. A failed check consumes the frame without input.
7. A lock, uncertain lock state, unexpected foreground, recognized protected surface, expiry or uncertain commit ends control. Stop and revocation cancel outstanding prompts. A gesture already delivered may complete. Best-effort finger or keyboard release cleans up partial reports. Only observations may be retried.

Token files contain 32 random bytes encoded as URL-safe text. The [registry](../Sources/Daemon/Storage.swift) persists SHA-256 digests under unique names, outside the checkout. Revocation removes the credential from disk and memory and signals its active connections, pending calls and grant. Reissuing the name creates a different credential object. A daemon restart restores neither a grant nor a pending decision.

## Device boundary

[DeviceControl](../Sources/CoreDevice/DeviceControl.swift) invokes Apple's installed [device command](https://developer.apple.com/documentation/xcode/interacting-with-devices-using-the-command-line) with fixed argument shapes and JSON output. It filters the inventory for the bound iPhone, mounts developer services when needed, checks lock state, launches an allowlisted app, captures PNG data and writes UTF-8 to the phone pasteboard through stdin. It never installs a package. Launch supplies the expected process ID when available. Accessibility checks independently match the foreground process and bundle.

The [service broker](../Sources/CoreDevice/ServiceBroker.swift) uses local XPC to retain a CoreDevice usage assertion and acquire two fixed service descriptors. The wire formats of those services are **version-dependent implementation details**. They are outside the documented command-line compatibility guarantee. An OS update can change the handshake, entitlement requirements, attributes, service identifiers or report layout. An unsupported response fails closed. The offline peers validate the protocol assumptions in this repository. They cannot prove that a given physical device accepts them.

The assertion request remains open for the lifetime of the connection. Its callback must report acceptance and then fulfillment before either descriptor can open. Progress events do not confer readiness. Completion of the request or loss of the callback ends the assertion. The next connection discards frames from the prior generation. A failed startup records the failing phase and fixed error code.

- The [accessibility channel](../Sources/CoreDevice/DTX.swift) handles callbacks and request replies separately. [Keyed archives](../Sources/CoreDevice/AXArchive.swift) are read as bounded property-list data, without instantiating classes named by the remote peer. The [tree](../Sources/CoreDevice/AXTree.swift) captures frames, labels, hierarchy, visibility, traits and first responder. Native IDs stay inside the session.
- Screen acquisition brackets the screenshot with accessibility observations and checks the lock. [Redaction](../Sources/CoreDevice/Redaction.swift) masks system edges and identified keyboards before producing a new JPEG and grayscale sample. Unsupported orientation or conflicting geometry stops the capture. Elements intersecting masks are excluded and visible parent references are remapped.
- [HID](../Sources/CoreDevice/HID.swift) checks available input services, then sends fixed touchscreen and keyboard reports over a [framed channel](../Sources/CoreDevice/RemoteMessages.swift). Taps verify the hit target. The entire swipe segment is checked against masks and risky elements. Input checks include time and cancellation before commitment and during a gesture. No raw key or report API is exported.
- `type_text` requires one visible, enabled, focused ordinary field. It replaces the clipboard and uses Select All and Paste. The driver rechecks focus and the tree before the chord. The session polls for the exact requested value on the same field. A mismatch or unreadable field is an error even after a successful device write. It never resends a paste to correct a mismatch.

## Privacy boundaries

The server keeps a current frame in memory. The screenshot command needs a temporary PNG path, so it uses a new owner-only temporary directory and removes it on return, including error paths. An abrupt process or power loss can interrupt cleanup. Only a redacted JPEG and filtered tree go to the authenticated client. Editable values and native identifiers are omitted from the tree response. Labels and pixels can still contain private information. The client may retain them. Clipboard data persists under the phone's own policy and may sync elsewhere.

The rotating audit contains a timestamp, fixed operation and result codes, and optionally a fixed failure code. It has no fields for tokens, client names, device identifiers, bundle IDs, coordinates, images, app text, typed data or raw service messages. Two files are kept, rotating around 256 KiB each. Diagnostics print readiness and count information. Avoid recording client output, screen captures or terminal history containing credentials.

The Mac login, its Keychain, executable, developer tool installation and local authentication UI form the trusted base. Another process with full control of that login could read client files or tamper with the program. A compromised device or misleading accessibility data can defeat semantic inference. Keep the owner present, restrict allowed apps and use isolated test data.
