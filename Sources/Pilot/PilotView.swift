import SwiftUI

/// Only consent handoff and session results live here. No target image or
/// cursor is presented by MuseMouse, including in its app-switcher snapshot.
struct PilotView: View {
    @ObservedObject var pilot: PilotSession
    @State private var copied = false
    private var live: Bool { pilot.phase != .ended }
    private var completed: Bool {
        pilot.result == .pilotDone || (pilot.result == .pilotEnd && pilot.outcome == .complete)
    }

    var body: some View {
        ZStack {
            Color(uiColor: .systemGroupedBackground).ignoresSafeArea()
            if !pilot.hidden {
                VStack(spacing: 24) {
                    ScrollView {
                        VStack(spacing: 20) {
                            if pilot.previousInterrupted {
                                Text("The previous session was interrupted. It won’t resume. Check the result before trying again.")
                                    .font(.body).lineSpacing(4)
                            }
                            if live { standby }
                            else { result }
                        }
                        .multilineTextAlignment(.center)
                        .padding(.top, 56).padding(.horizontal, 8)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    if live {
                        Button { pilot.stop() } label: {
                            Label(String(localized: "Stop"), systemImage: "stop.fill").frame(maxWidth: .infinity, minHeight: 34)
                        }
                        .accessibilityIdentifier("pilot-stop")
                        .tint(.red)
                    } else {
                        Button { pilot.close() } label: {
                            Text(String(localized: "Close")).frame(maxWidth: .infinity, minHeight: 34)
                        }
                    }
                }
                .padding(24)
                .font(.headline)
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            pilot.hiddenForSwitcher()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            pilot.leave()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            pilot.resume()
        }
    }

    @ViewBuilder private var standby: some View {
        Image(systemName: pilot.phase == .waiting ? "bubble.left.and.bubble.right" : "iphone")
            .font(.system(size: 44, weight: .medium)).foregroundStyle(.tint)
        let window = pilot.progress.window
        TimelineView(.explicit([window.lowerBound, window.upperBound])) { _ in
            let status = pilot.progress.status(at: .now)
            VStack(spacing: 8) {
                Text(status.title)
                    .font(.title2.bold())
                    .accessibilityIdentifier(pilot.marker)
                if status.active {
                    HStack {
                        Text("Up to")
                        Text(timerInterval: window, showsHours: false)
                            .monospacedDigit().frame(width: 60)
                    }
                    .font(.headline)
                }
            }
        }
        if pilot.roaming {
            ProgressView()
            Text(String(localized: "When Muse opens, tell it what you want to do."))
                .font(.headline)
            Text(String(localized: "During this session, Muse can see the apps it opens, tap, swipe and type."))
                .font(.body).lineSpacing(4)
            Text(String(localized: "Go to the Home Screen to stop. The session lasts up to three minutes."))
                .font(.subheadline).lineSpacing(4).foregroundStyle(.secondary)
        } else if pilot.phase == .waiting, let target = pilot.target {
            if pilot.returned {
                Text(String(localized: "If you already sent your request, stay here. You don’t need to check for a reply in Muse."))
                    .font(.body).lineSpacing(4)
            } else {
                Text(pilot.canStartFromMuse
                     ? String(localized: "Open Muse and say “Use my phone,” followed by what you want to do in \(target.title). Stay in Muse.")
                     : String(localized: "Tell Muse “Use my phone” and what you want to do in \(target.title). Return here right away."))
                    .font(.body).lineSpacing(4)
                #if !targetEnvironment(simulator)
                if pilot.target == .clock {
                    Button {
                        let sample = String(localized: "Use my phone. Open the stopwatch in Clock. Check the screen and switch to timers. Stop when you see the timers. Don’t start anything.")
                        UIPasteboard.general.setItems([["public.utf8-plain-text": sample]],
                                                     options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(180)])
                        copied = true
                    } label: {
                        Label(copied ? String(localized: "Copied") : String(localized: "Copy a two-step Clock request"),
                              systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(.bordered).font(.subheadline.weight(.medium))
                }
                #endif
            }
            Text(String(localized: "Watch when \(target.title) opens. Going Home or switching apps stops the session."))
                .font(.subheadline).lineSpacing(4).foregroundStyle(.secondary)
        } else {
            ProgressView()
            if pilot.remote && pilot.phase == .linking {
                Text(String(localized: "Wait here for the connection. Screen sharing hasn’t started."))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var result: some View {
        let code = pilot.result ?? .pilotStopped
        Image(systemName: completed ? "checkmark.circle.fill" : "stop.circle.fill")
            .font(.system(size: 52)).foregroundStyle(completed ? Color.green : Color.orange)
        let title = completed || code == .pilotEnd ? String(localized: "Session ended") : String(localized: "Session stopped")
        Text(code.outOfTime ? SessionStatus.outOfTime.title : title).font(.title2.bold())
        Text(explanation(code)).font(.body).lineSpacing(4)
        VStack(spacing: 8) {
            Text(String(localized: "Screens checked after an action · \(pilot.count)"))
            Text(code.rawValue).monospaced().bold()
        }
        .foregroundStyle(.secondary).font(.subheadline)
    }

    private func explanation(_ mark: Mark) -> String {
        switch mark {
        case .pilotOwnerRequired: return String(localized: "Control has stopped. Review the action in the app and complete it yourself if appropriate.")
        case .pilotAppUnavailable: return String(localized: "The app didn’t open. Make sure Muse and the requested app are installed.")
        case .pilotNoField: return String(localized: "No text was entered. The tapped field could not be verified.")
        case .pilotDone: return String(localized: "The screen changed after the action. Check the result in the app.")
        case .pilotEnd:
            switch pilot.outcome {
            case .complete: return String(localized: "Muse reports that it completed your request. Check the result in the app.")
            case .uncertain: return String(localized: "Muse was unsure how to proceed or verify the result. Check the app.")
            case .declined: return String(localized: "Muse declined the request. Check your conversation for details.")
            case .needsConfirmation: return String(localized: "Muse needs your confirmation. Reply in Muse and start a new session to continue.")
            case nil: return String(localized: "Muse ended the session. Check the result in the app.")
            }
        case .pilotStopped: return String(localized: "This session no longer accepts commands.")
        case .pilotUnsafe: return String(localized: "Keep the phone upright and the screen still. Check for permission prompts or password fields.")
        case .pilotStale: return String(localized: "The screen changed before the next action, so it was canceled.")
        case .pilotVersion: return String(localized: "Update both apps from your Mac, then open MuseMouse again.")
        case .pilotReturnTimeout: return String(localized: "Return to MuseMouse Settings immediately after sending your request in Muse.")
        case .pilotWrongSource: return String(localized: "Muse wasn’t confirmed in front. No screen was shared. Stay in Muse after sending your next request.")
        case .pilotTooLittleTime: return String(localized: "Too little time was left to verify the next action. Try a shorter request.")
        case .pilotFocusLost: return String(localized: "The app left the foreground. The next action was canceled.")
        case .pilotLeft: return String(localized: "The required screen was no longer active.")
        case .pilotNoMatch: return String(localized: "The label could not be read or matched more than once.")
        case .pilotOCRTimeout: return String(localized: "Text recognition timed out before the next action.")
        case .pilotUnchanged: return String(localized: "No change was detected after the action. MuseMouse stopped without retrying.")
        case .pilotUnknown: return String(localized: "The last action could not be verified. Check the app before trying again.")
        case .backgroundEnded where pilot.remote && !pilot.hasFrame:
            if pilot.canStartFromMuse {
                return String(localized: "iOS ended the wait before a screen was shared. Prepare your request, reopen MuseMouse, then send it and stay in Muse.")
            }
            return String(localized: "iOS ended the wait before a screen was shared. Next time, come back here as soon as you send your request.")
        case .backgroundEnded where pilot.remote && pilot.sentFrames > 0 && pilot.count == 0:
            return String(localized: "iOS ended the session after sharing the first screen and before any action. Prepare your request before reopening MuseMouse, then send it in Muse right away.")
        case .backgroundEnded: return String(localized: "iOS ended background processing. Try a shorter request.")
        case .pilotTimeout, .pilotSlow: return String(localized: "The session timed out.")
        case .pilotConnection: return String(localized: "Muse disconnected. Check the connection and the session log.")
        case .unreachable, .wakeUnavailable, .handshakeFailed, .handshakeClosed, .socketTimeout:
            return String(localized: "Open Muse and make sure chat works, then open MuseMouse again.")
        case .rateLimited, .wakeLimited:
            return String(localized: "Muse is limiting connections. Try again later.")
        case .socketOffline, .networkError:
            return String(localized: "Couldn’t reach Muse. Check your internet connection and try again.")
        case .invalidHandshake, .tlsFailure, .upgradeRejected:
            return String(localized: "A secure connection to Muse couldn’t be established. No screen was shared. Check the session log.")
        case .denied: return String(localized: "Check gadget permissions and pairing in Muse.")
        case .noPairing, .unpaired, .tokenExpired: return String(localized: "Check the Muse gadget pairing in MuseMouse Settings.")
        case .pilotLost: return String(localized: "The session disconnected. Open MuseMouse and try again.")
        default: return String(localized: "See the session log in MuseMouse Settings for details.")
        }
    }
}
