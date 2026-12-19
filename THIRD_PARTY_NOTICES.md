# Third-party notices

## Muse Gadget SDK

Copyright (c) Meta Platforms, Inc. and affiliates.
[Apache License, Version 2.0](LICENSE).

MuseMouse implements the [official Muse Gadget SDK protocols](https://github.com/meta/muse-gadget-sdk/tree/cc3091e9c687fe4e5ea440827d4587252b73efd1/linux/src/musegadget)
for Apple platforms. The following parts adapt the SDK in Swift.

- The Mac registration tool uses the community pairing and Bluetooth framing
  protocols from `ble_setup.py`, `ble_framing.py` and `pairing.py`. It adds a Mac
  confirmation step and a local file transfer for the iPhone.
- The app uses the service and transport protocols from `link_client.py`,
  `noise/`, `muse_api.py`, `server_hosts.py` and `service.py`. It adds a
  foreground-initiated session, Keychain storage, bounded recovery and tools for
  supervised interaction with iPhone apps.
- Optional tests use the SDK's Python implementation and published test vectors
  from a separate checkout. No Python runtime is shipped with the app.

The [SDK token terms](https://gadgets.muse.ai/sdk-terms) govern use of the
Muse service. This community project is independent of Meta and Apple.
