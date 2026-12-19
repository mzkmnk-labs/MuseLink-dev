<img src="Resources/Assets.xcassets/LinkMark.imageset/LinkMark.png" width="84" alt="">

# MuseMouse

[日本語](README.ja.md) · [Set up an iPhone](docs/setup.md) · [How it works](docs/architecture.md) · [Contribute](CONTRIBUTING.md)

Ask Muse to use apps on your own iPhone while you watch. After setup, open **MuseMouse** (the Runner), wait for Muse and describe what you want. Muse chooses the next step from the screen. You see the actual app open and change on your phone.

> Use my phone. Open Clock, show the stopwatch, then switch to timers. Stop there without starting anything.

**Development preview for supervised testing.** You need a Mac for initial registration, signing and updates. Sessions run on the iPhone with an internet connection. There is no companion board, desktop relay, Shortcuts workflow or change to your VPN. This repository distributes source code. It includes no account, token, profile or signed app.

## Try it

1. Use an iPhone running iOS 27 or later that you own and can supervise. On your Mac, install Xcode 27 and XcodeGen.
2. [Sign and install both apps](docs/setup.md#2-prepare-development-signing). You can first try a local navigation example without a Muse account. A development-signed Apple UI test Runner is required for screen control.
3. [Register your Muse account](docs/setup.md#4-register-with-muse-once) with your own SDK token, import the pairing file in **MuseMouse Settings** and choose **Enable automatic sessions**. Delete both copies of the transfer file after import.
4. Open **MuseMouse** to authorize one session. MuseMouse Settings briefly appears and opens Muse. Send your request promptly. To stop, go Home or use **Stop** when available.

Opening MuseMouse Settings or importing a file never starts a session. You can switch back to manual starts there. If you cannot sign the optional progress widget, the [two-app setup](docs/setup.md#2-prepare-development-signing) also works without it.

## What a session can do

- Open a supported app or switch to another installed app with a known bundle ID. The list of installed apps stays private.
- Read masked images, select numbered controls, tap coordinates, swipe in four directions and type one line into a focused ordinary field. A local comparison reports whether input matched.
- Navigate a sequence of up to 20 named steps per request. Each step checks the current screen locally. Only the final observation goes back to Muse for that request.
- Show a session phase, check count and time limit in a Live Activity or the iOS background progress display when available.

There is **no fixed action count per session**. The session ends within three minutes and iOS can stop it earlier. App changes outside the session, stale screens, alerts, secure fields and uncertain input can interrupt the request. Some apps and controls will be unavailable. Signing can expire.

## Before sharing your screen

**A session can share personal information and trigger real actions across apps.** Close private content and hide notification previews. Start on a test phone, stay present and check the result. Masking can miss banners and information in the app itself. Typed text can be visible in the image even when the verification result contains no text.

The Runner stops for recognized payment, deletion and Wallet actions. These checks depend in part on labels and can miss an action or stop an innocent one. Muse cannot approve a stopped session. Review and complete any intended action yourself. Stopping cannot undo input already sent.

See the [data flow and limits](docs/architecture.md), [security policy](SECURITY.md) and [offline test guide](CONTRIBUTING.md).

## License and service

MuseMouse is an independent project for personal experiments. Its Swift implementation adapts the [Muse Gadget SDK](https://github.com/meta/muse-gadget-sdk) communication protocols. Apple's XCTest provides the UI test primitives. Neither Meta nor Apple sponsors this project.

The source uses [Apache-2.0](LICENSE). See [NOTICE](NOTICE) and [third-party notices](THIRD_PARTY_NOTICES.md). Access to Muse is subject to the separate [SDK token terms](https://gadgets.muse.ai/sdk-terms). Use your own account for personal, non-commercial testing. Never publish or embed a token in a public build.
