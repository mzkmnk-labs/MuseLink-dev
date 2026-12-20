import SwiftUI

struct ActivityView: View {
    @ObservedObject var model: LinkModel
    private enum Copy { case latest, earlier }
    @State private var copied: Copy?

    var body: some View {
        Group {
            if model.entries.isEmpty {
                ContentUnavailableView("No activity yet", systemImage: "clock.arrow.circlepath",
                    description: Text("Pairing and session events will appear here."))
            } else {
                List {
                    if !model.latest.isEmpty {
                        Section {
                            if let launch = model.latest.last(where: { $0.code == .pilotLaunch }) {
                                LabeledContent("Last launch received") {
                                    Text(Date(timeIntervalSince1970: Double(launch.at) / 1000),
                                         format: .dateTime.month().day().hour().minute().second())
                                        .monospacedDigit()
                                }
                            }
                            Button {
                                model.copySession()
                                copied = .latest
                            } label: {
                                if copied == .latest { Label("Copied", systemImage: "checkmark") }
                                else { Label("Copy latest session", systemImage: "doc.on.doc") }
                            }
                            .accessibilityIdentifier("copy-session")
                            if model.hasEarlierAttempt {
                                Button {
                                    model.copySession(earlier: true)
                                    copied = .earlier
                                } label: {
                                    if copied == .earlier { Label("Copied", systemImage: "checkmark") }
                                    else { Label("Copy earlier app attempt", systemImage: "clock.arrow.circlepath") }
                                }
                                .accessibilityIdentifier("copy-earlier-attempt")
                            }
                        } footer: {
                            Text("Copies event codes, timestamps, the app build and iOS version for five minutes. No screens, prompts or typed text.")
                        }
                    }
                    Section("Recent events") {
                        ForEach(Array(model.entries.enumerated()), id: \.offset) { _, entry in
                            HStack(spacing: 14) {
                                Text(verbatim: entry.code.rawValue)
                                    .font(.subheadline.monospaced().weight(.semibold))
                                    .foregroundStyle(.tint)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(entry.code.summary).font(.subheadline.weight(.medium))
                                    HStack {
                                        Text(Date(timeIntervalSince1970: Double(entry.at) / 1000),
                                             format: .dateTime.month().day().hour().minute().second())
                                        if let ms = entry.ms { Text(verbatim: "· \(ms) ms") }
                                    }.font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                }
                            }.accessibilityElement(children: .combine)
                        }
                    }
                }
            }
        }
        .navigationTitle("Activity")
        .toolbar {
            if !model.entries.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Clear activity", systemImage: "trash") { model.alert = .clear }
                }
            }
        }
        .onDisappear { copied = nil }
        .onChange(of: model.entries) { copied = nil }
        .task(id: copied) {
            if copied != nil {
                try? await Task.sleep(for: .seconds(2))
                copied = nil
            }
        }
    }
}

extension Mark {
    var summary: String {
        switch self {
        case .imported: String(localized: "Pairing saved")
        case .badFile: String(localized: "Invalid pairing file")
        case .forgotten: String(localized: "Pairing removed")
        case .storageFailed: String(localized: "Keychain unavailable")
        case .tokenExpired, .unpaired, .noPairing: String(localized: "Pair again to connect")
        case .lookingUp, .handshake, .helloSent, .helloReceived, .registering: String(localized: "Connecting to Muse")
        case .refreshing: String(localized: "Refreshing access")
        case .denied, .rejected, .refused: String(localized: "Request refused")
        case .rateLimited, .wakeLimited, .wakeHeld: String(localized: "Wait before reconnecting")
        case .noVM, .unreachable, .wakeUnavailable, .wakeFailed, .gateway502, .gateway503, .gateway504:
            String(localized: "Muse unavailable")
        case .networkError, .handshakeFailed, .handshakeClosed, .invalidHandshake, .tlsFailure,
             .socketOffline, .upgradeRejected, .serviceError: String(localized: "Connection failed")
        case .waking, .wakeAccepted, .reconnecting: String(localized: "Reconnecting to Muse")
        case .live, .pilotReady: String(localized: "Connected to Muse")
        case .disconnected, .pilotConnection: String(localized: "Muse disconnected")
        case .socketTimeout, .timedOut, .pilotTimeout, .pilotSlow, .pilotReturnTimeout:
            String(localized: "Session timed out")
        case .ended, .pilotEnd: String(localized: "Session ended")
        case .pilotFinishRequested: String(localized: "Muse requested the end of the session")
        case .pilotReplyUnconfirmed: String(localized: "Could not confirm sending the final reply")
        case .backgroundEnded, .pilotProcessingExpired, .pilotGraceExpired, .pilotTimeUnavailable:
            String(localized: "iOS ended background work")
        case .pilotLaunch: String(localized: "Settings received the Runner launch")
        case .pilotLocal: String(localized: "Local session started")
        case .pilotRemote, .pilotAutomatic: String(localized: "Muse session started")
        case .pilotLinked: String(localized: "Runner connected")
        case .pilotCapture, .pilotFrame: String(localized: "Screen read")
        case .pilotSent: String(localized: "Screen shared with Muse")
        case .pilotCheck, .pilotRefreshNear, .pilotRefreshGlobal: String(localized: "Screen rechecked")
        case .pilotDecision, .pilotPoint, .pilotSwipe, .pilotHorizontal, .pilotType:
            String(localized: "Action requested")
        case .pilotCommit: String(localized: "Input requested from Runner")
        case .pilotInputReturned: String(localized: "Input call returned")
        case .pilotChanged, .pilotDone: String(localized: "Screen change detected")
        case .pilotStopped, .pilotFocusLost: String(localized: "Session stopped")
        case .pilotLeft: String(localized: "The required screen was no longer active.")
        case .pilotInterrupted: String(localized: "Previous session interrupted")
        case .pilotHandoff: String(localized: "Settings moved to the background")
        case .pilotMuseReady: String(localized: "Runner confirmed Muse in front")
        case .pilotWaiting, .pilotOpenForConnection:
            String(localized: "Waiting in Muse")
        case .pilotLost, .pilotBusy, .pilotVersion: String(localized: "Reopen MuseMouse")
        case .pilotUnsafe, .pilotStale, .pilotWrongSource, .pilotInvalid, .pilotRejected, .pilotNoMatch:
            String(localized: "Screen check failed")
        case .pilotUnchanged: String(localized: "No screen change detected")
        case .pilotUnknown: String(localized: "Check the last action before trying again")
        case .pilotDirect, .pilotReturned, .pilotFromMuse: String(localized: "App handoff")
        case .pilotProcessing, .pilotGrace, .pilotTimeReported: String(localized: "Background time checked")
        case .pilotOCRTimeout, .pilotImageOnly: String(localized: "Text recognition unavailable")
        case .pilotDeclined, .pilotReportedDeclined: String(localized: "Muse declined")
        case .pilotReportedComplete: String(localized: "Muse reported completion")
        case .pilotReportedUncertain: String(localized: "Muse could not verify the result")
        case .pilotTooLittleTime: String(localized: "Insufficient time for another action")
        case .pilotNeedsConfirmation: String(localized: "Muse needs confirmation")
        case .pilotOpen: String(localized: "Opening an app")
        case .pilotActivating: String(localized: "Runner is activating the app")
        case .pilotAppUnavailable: String(localized: "Couldn’t open the app")
        case .pilotNoField: String(localized: "Text field not verified")
        case .pilotOwnerRequired: String(localized: "Review this action yourself")
        case .pilotElements: String(localized: "Visible controls found")
        case .pilotFallback: String(localized: "Using the screen image")
        case .pilotPath: String(localized: "Navigation sequence started")
        case .pilotPathStopped: String(localized: "Navigation sequence paused")
        case .pilotTypedMatch: String(localized: "Typed text verified")
        case .pilotTypedOther: String(localized: "Typed text did not match")
        case .pilotTypedUnknown: String(localized: "Couldn’t verify typed text")
        case .pilotAppReady: String(localized: "App opened")
        case .pilotFieldReady: String(localized: "Text field ready")
        case .pilotFieldPending: String(localized: "Waiting for the field or keyboard")
        case .pilotKeyboardMissing: String(localized: "Keyboard not detected")
        case .pilotFieldUnverified: String(localized: "Text field not verified")
        case .pilotBeforeOpen: String(localized: "Left Muse before opening an app")
        case .pilotElementTap: String(localized: "Control tap requested")
        case .pilotCoordinateTap: String(localized: "Coordinate tap requested")
        case .pilotInputPending: String(localized: "Waiting for the action result")
        case .pilotCollect: String(localized: "Checking the pending action")
        case .pilotSystemAlert: String(localized: "System alert detected")
        case .pilotAppAlert: String(localized: "App alert detected")
        case .pilotSecureField: String(localized: "Secure field detected")
        case .pilotKeyboardQuery: String(localized: "Couldn’t confirm the keyboard elements")
        case .pilotKeyboardGeometry: String(localized: "Invalid keyboard bounds")
        case .pilotPanelInspection: String(localized: "Couldn’t check additional windows")
        case .pilotInputPanel: String(localized: "Possible input panel in another window")
        case .pilotUncoveredKey: String(localized: "Keyboard detected without a matching mask")
        case .pilotKeyboardVisibility: String(localized: "Keyboard visibility changed during the check")
        case .pilotKeyboardMoved: String(localized: "Keyboard edge moved during the check")
        case .pilotKeyboardOverlap: String(localized: "Keyboard extended beyond the mask")
        case .pilotKeyboardMask: String(localized: "Keyboard mask could not be verified")
        case .pilotImageFailed: String(localized: "Couldn’t prepare a portrait image")
        case .pilotNoSample: String(localized: "No screen sample verified in time")
        case .pilotOneSample: String(localized: "Only one screen sample verified")
        case .pilotGeometryChanged: String(localized: "Screen size or mask changed")
        case .pilotLargeChange: String(localized: "Large visual change detected")
        case .pilotNeedsSample: String(localized: "Small change needed another check")
        case .pilotFinalReview: String(localized: "Time ran out during final screen review")
        case .pilotUnstable: String(localized: "Screen verification incomplete")
        case .pilotReduced: String(localized: "Reduced the masked image for sharing")
        case .pilotFieldMissing: String(localized: "No verified field for this tap")
        case .pilotFieldAmbiguous: String(localized: "Text field or focus is ambiguous")
        case .pilotFieldChanged: String(localized: "The tapped field no longer matches")
        case .pilotFieldExpired: String(localized: "Text field check expired")
        case .pilotPendingSent: String(localized: "Sent pending status to Muse")
        case .pilotPendingBlocked: String(localized: "Blocked another action while waiting")
        case .pilotDispatching: String(localized: "Runner is starting the input")
        }
    }
}
