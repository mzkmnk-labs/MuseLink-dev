# Set up MuseMouse on your iPhone

[日本語](setup.ja.md) · [Project overview](../README.md)

Use a development iPhone you own and can supervise. A Mac prepares two local builds and handles initial Muse registration. After setup, open **MuseMouse** (the Runner) on the phone to start a session. The Mac can be disconnected. You may need it again to renew signing, update both builds or repeat setup.

**Before starting a session**, close private screens, hide notification previews and finish first-run prompts in the apps you intend to use. Muse can receive screenshots of the apps it opens, including text and notifications. It can interact with other apps without asking you before each input. Go to the Home Screen to stop. Stopping cannot undo a tap, swipe or message already sent.

## 1. Prepare your Mac and phone

- Use Xcode 27 with support for your iOS version, [XcodeGen](https://github.com/yonaskolb/XcodeGen), Python 3.9 or later and an iPhone running iOS 27 or later. Select the full Xcode installation for command line tools.
- Connect the unlocked iPhone to Xcode, trust your own Mac, review Apple's [Developer Mode instructions](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device) and wait for device preparation to finish. Enabling Developer Mode changes your device's security settings.
- For remote sessions, sign in to Muse on the iPhone. You need internet access and your own [Muse Gadget SDK token](https://gadgets.muse.ai/settings/sdk-tokens). Review the [SDK terms](https://gadgets.muse.ai/sdk-terms). The local test below needs no Muse token.

From the repository root, run the offline checks, then generate and open the Xcode project. The checks do not launch a Simulator, connect to a phone, start Bluetooth or sign an app.

```sh
bash Tests/Setup/run.sh
xcodegen generate --spec project.yml
open MuseMouse.xcodeproj
```

## 2. Prepare development signing

Sign in to your Apple Account in Xcode. A **Personal Team** can provide free development signing for personal device testing and requires periodic reprovisioning. A paid team needs permission to sign for the device and each bundle ID below. Neither account type guarantees that Xcode can provision the standalone UI test runner on your device. See [Apple's account overview](https://developer.apple.com/help/account/basics/about-your-developer-account) and [device setup](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices).

The default build embeds **MuseProgress** inside MuseMouse Settings. The Live Activity shows **Working** or **Waiting**, a countdown and **Stop**. **Out of time** means the displayed allowance has run out. If the previous session was interrupted, the next start reminds you to check the result. Nothing resumes automatically. You still install just two apps.

| Target | Development profile for your iPhone |
| --- | --- |
| MuseMouse (MuseMouse Settings) | `<base>` |
| MuseProgress | `<base>.progress` |
| MusePilot (MuseMouse) | `<base>.pilot.xctrunner` for the Runner, which embeds the `<base>.pilot` test bundle |

1. Pick a unique reverse-DNS base bundle ID you control. In the generated project's Build Settings, set `MUSELINK_BUNDLE_ID` for all configurations. The project default `dev.muselink.ios` is for development builds. Keep the same base ID and team for updates.
2. In **Signing & Capabilities**, select the same development team for each target. Enable automatic signing if you want Xcode to create or renew these profiles.
3. Select your physical iPhone as the destination. Use **Product → Build** for MuseMouse and **Product → Build For → Testing** for MusePilot. Resolve signing errors in Xcode first. Keep these settings local. Generating the project again replaces edits to the generated project.

**If you cannot provision MuseProgress**, close the project and run `xcodegen generate --spec project-core.yml`. Reopen `MuseMouse.xcodeproj` and repeat the signing steps for MuseMouse and MusePilot only. This build keeps the same session controls in the app and supports the system progress display when iOS runs the background task. It omits the custom Live Activity.

## 3. Install both apps

Copy the full iPhone identifier from Xcode's Devices and Simulators window. Get your 10-character development team ID from the resolved `DEVELOPMENT_TEAM` build setting. Run the block below and enter these values plus your base ID when prompted. No SDK token is used here.

**For the build without MuseProgress**, add `--without-activity` immediately after `--install` in the command below. Use the flag on each update while you use this configuration.

```sh
(
  printf 'iPhone identifier > '
  read -r DEVICE_ID
  printf 'Apple development team ID > '
  read -r TEAM_ID
  printf 'Base bundle ID > '
  read -r BUNDLE_ID
  bash scripts/install-device.sh --install --device "$DEVICE_ID" \
    --team "$TEAM_ID" --bundle-id "$BUNDLE_ID"
)
```

The installer regenerates the project and builds both apps with existing local development signing. It checks the signatures, bundle IDs and profiles of both apps and, by default, MuseProgress before installing or updating **MuseMouse Settings** and **MuseMouse** on the selected iPhone. It never selects a device by name, requests portal updates or launches either app. Look for two `I14` messages. The installs happen sequentially. If only one succeeds, resolve the error and install the matching pair before starting a session.

### Which app should I open?

| Use | Display name and icon requested by the build | Previous name / build product |
| --- | --- | --- |
| Start a session | **MuseMouse** · cursor | MusePilot-Runner · `MusePilot-Runner.app` |
| Pair, change modes or view activity | **MuseMouse Settings** · gear with a cursor | MuseMouse · `MuseMouse.app` |

On an update, check both apps before starting. The build now assigns the cursor to the Runner. The actual Home Screen labels and icons need confirmation on a development-signed iPhone. The Runner may have a suffix such as `-Runner`. If unsure, check the full names in the App Library before tapping.

To keep just the start icon on the Home Screen, touch and hold **MuseMouse Settings**, choose **Remove App → Remove from Home Screen** and keep both apps installed. Swipe left past the last Home Screen and search the App Library for **MuseMouse Settings**. Opening it or importing a pairing file never starts a session.

**Optional local check** — Open MuseMouse before pairing. MuseMouse Settings starts in **On this device** mode. Select **Clock**, tap the **Stopwatch → Timers** example to fill in the labels, then tap **Start** within 90 seconds. If your Clock app uses another language, enter its actual tab labels separated by `→`. Allow local network access for the connection on this phone if prompted. Watch for the Clock tabs to change. This checks the runner without sending screenshots to Muse.

## 4. Register with Muse once

1. Run `bash scripts/muse-pair.sh` in a private, interactive Mac terminal. Paste your own SDK token at the hidden prompt and press Return. Never paste it into a command, chat or issue. If you already keep it in a private file outside this checkout, you can instead run `bash scripts/muse-pair.sh --token-file "$TOKEN_FILE"` with the absolute path in `TOKEN_FILE`. The file must belong to you, have owner-only permissions (such as `0600`) and have no other hard links. Symbolic links are rejected.
2. Allow Bluetooth for this setup if prompted. Wait for `READY`. In Muse on the iPhone, open **Settings → Devices → Developer mode** and allow community devices. Choose **Add Device → MG-mac**. Look back at your Mac immediately.
3. At `P02`, approve **only if you just selected MG-mac yourself**. Click **Allow connection** or press Return in the terminal within 90 seconds. Approval sends your SDK token to the connected phone. Cancel unexpected requests with Control-C.
4. If a Wi-Fi scan appears, approve on the Mac first. After `P09`, tap **Try Again** if needed, then select **Use current connection**. Leave the password empty. This entry represents the phone's existing connection. MuseMouse does not scan for Wi-Fi networks or change your VPN.
5. Wait for `P00`. In Finder, use **Go → Go to Folder** and enter `~/Library/Application Support/MuseLink`. The transfer folder still uses the original app name. Transfer `muse-pairing.json` privately to **On My iPhone** in Files, for example via AirDrop to your own phone. The file contains account credentials. Keep it out of cloud storage, shared folders, repositories and support tickets.
6. In **MuseMouse Settings**, choose **Import pairing file** and select the JSON file. Choose **Enable automatic sessions** to start automatically when you open MuseMouse, or **Keep manual mode** to choose a test each time. After successful import, remove the transfer file from both devices, including Trash and Recently Deleted.

## 5. Start a supervised session

With automatic sessions enabled, opening **MuseMouse** authorizes screen sharing and input for that session. Hold the iPhone in portrait. MuseMouse Settings appears briefly and opens Muse. Send a short request as soon as Muse opens, then watch without switching apps. You don't have to open Clock first.

> Use my phone. Open Clock, show the stopwatch, then switch to timers. Stop there without starting anything.

Home stops the session. Use **Stop** in MuseMouse Settings or on its Live Activity when available. If iOS switches to its own progress display, use the system cancel control. The session has a three-minute maximum and no fixed action count. Recognized payments, deletions and Wallet requests end the session for you to review. Detection can miss actions. Typed content can appear in a screenshot. iOS can end background work early. Keep the request short and check the result yourself. To change modes, open MuseMouse Settings and use **Settings → Start automatically with MuseMouse**. In manual mode, open MuseMouse. In MuseMouse Settings, choose **Ask Muse** or **On this device** and tap **Start** within 90 seconds.

## Troubleshooting

For automatic start, open **MuseMouse** (cursor) once and let it open **MuseMouse Settings**, then Muse. Wait for Muse to appear automatically before sending a request.

| Signal | Next step |
| --- | --- |
| The cursor app stays black or returns Home | After the attempt ends, check **MuseMouse Settings → Activity** for a new `U01`. If the last launch is older, the displayed session belongs to a previous attempt. With no session running, close just the unresponsive cursor app in the app switcher. Try once on the unlocked phone with mirroring stopped. Keep your pairing and VPN settings. |
| `M30` then `U25` without `U05` | A required screen was no longer active during connection setup. `U04` confirms the local Runner link, `U05` confirms Muse registration and `U58` confirms Muse in front. Avoid switching apps yourself during startup. |
| `I04` / `I06` | Check the profiles, team, base ID and device in Xcode for every target in step 2. If only MuseProgress cannot be provisioned, follow the `project-core.yml` and `--without-activity` instructions above. |
| `I12` | Installation could not be confirmed. Check the unlocked phone before trying again. |
| `P04` | Check the transfer folder. The helper never overwrites an existing pairing file. |
| `P07` / `P12` | Approval expired or Bluetooth disconnected. Restart the helper if it exited. Select MG-mac again and watch the Mac. |
| `P03` | Account verification failed. Check Muse sign-in and connectivity. No file was created. |
| `U63` then `U23` before the first `U07` | The app opened but no screen was shared. Check the preceding code in **Activity → Copy latest session**. Handle any system prompt (`U86`), app alert (`U87`) or secure field (`U88`) yourself. For `U89` or `U90`, check the keyboard or portrait orientation. |
| `U91` after opening an app | Screen verification did not finish. If the check timed out, the code before `U91` identifies incomplete sampling (`M45`–`M46`), a change in size or mask (`M47`), a visual change (`M48`–`M49`) or final review (`M50`). Report only the codes. |
| `U89` then `U23` after tapping a field | The Runner withheld the image because it could not verify the keyboard mask. Check for a preceding `M52`–`M59` in Activity. If you see `U29`, check what happened on the phone before doing anything else. Do not repeat the tap automatically. |
| `U20` with no `U63` | The Runner started activating the app but has not confirmed it in front. While `input_pending` is true, Muse should use only `phone.screen` to collect the result. Do not open the app again during this wait. |
| `U28` | The app looked unchanged after input. Check the page and any row actions before continuing. A horizontal swipe can act on a list item even when there is no visible change. Do not repeat the gesture automatically. |
| `U51` or `U65` / `M42` | Time ran short or iOS ended background execution. Check the app first. Earlier steps may have run. For a new request, ask only for the remaining steps. A clear sequence of tab names in one app can use a single call. |
| A search field moves or the tap is still pending | If Muse sees `refresh_once`, it should read the screen once. If it sees `input_pending`, it should collect the result with `phone.screen`. Do not repeat the tap. Check for a prompt covering the field. |
| Text was not verified | `U77` means the field passed the readiness check. `U74` confirms a local match. For `U79`, `U80` or `U93`–`U96`, check the keyboard and field. For `U29`, `U75` or `U76`, check what was actually entered before doing anything else. |
| The latest session ends with `U81` and `U44` | Muse lost foreground before any app request. **Activity → Copy earlier app attempt** selects the most recent earlier session with an app request or frame, if available. |
| Muse opens but stops after one screen | Prepare a short draft before starting the next session. Send it as soon as Muse opens automatically. Check **Activity → Copy latest session** in MuseMouse Settings after the session ends. |

See the [diagnostic guide](architecture.md#useful-diagnostic-codes) for session codes. When reporting a problem, share only the necessary event codes and versions. Omit identifiers, timestamps, screenshots of personal data, pairing files and raw Xcode output. In MuseMouse Settings, **Settings → Forget pairing** clears the local registration. To remove the remote gadget, use Muse's device settings. If a token was exposed, revoke it in [SDK tokens](https://gadgets.muse.ai/settings/sdk-tokens).
