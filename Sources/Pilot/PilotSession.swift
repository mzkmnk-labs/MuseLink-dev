import SwiftUI
import UIKit

/// One owner-initiated session. A nil target is possible only with a new
/// Runner ticket. The runner presents Muse before it accepts an app choice.
@MainActor final class PilotSession: ObservableObject {
    enum Phase { case linking, waiting, reading, thinking, ended }
    enum LocalStep {
        case find(String), gesture(PilotMotion)

        init?(_ raw: String) {
            switch raw {
            case "↑", "Swipe up": self = .gesture(.swipeUp)
            case "↓", "Swipe down": self = .gesture(.swipeDown)
            case "Swipe left", "Swipe right", "左スワイプ", "右スワイプ":
                let left = ["Swipe left", "左スワイプ"].contains(raw)
                guard let motion = PilotMotion.directed(left ? "left" : "right") else { return nil }
                self = .gesture(motion)
            default:
                guard (1...160).contains(raw.utf8.count),
                      raw == raw.trimmingCharacters(in: .whitespacesAndNewlines),
                      !raw.unicodeScalars.contains(where: {
                          CharacterSet.controlCharacters.contains($0) ||
                          CharacterSet.newlines.contains($0) || $0.properties.isBidiControl
                      }) else { return nil }
                self = .find(raw)
            }
        }
    }

    let target: PilotTarget?
    var roaming: Bool { target == nil }
    private var museReady = false
    private var activationPending = false
    private var openingMuse: Task<Void, Never>?
    private var currentApp: String?
    let steps: [LocalStep]
    var remote: Bool { steps.isEmpty }
    var canStartFromMuse: Bool { remote && PilotFeatures.fromMuse }
    private var reading: PilotReading {
        if remote { return .hints }
        return .local(steps.map { if case .find = $0 { return true }; return false })
    }
    private let offer: TapTicket.Offer
    private let journal: Journal
    private let started = ContinuousClock.now
    private var wire: PilotWire?
    private var session: GadgetSession?
    private var worker: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private let work = PilotWork()
    private let live = PilotLiveProgress()
    private var pendingEnd: Mark?
    private var replyTimer: Task<Void, Never>?
    private var lastPublished: [PilotElement]?
    private var askingMuse = false
    private var direct = false
    private var leftForTarget = false
    private var watching: Task<PilotPacket, Error>?
    private var exchanging = false
    private var inDoubt = false
    private var pendingAction: PilotPendingAction?
    private var activatingTarget = false
    private let reportDelay: Duration
    private var observed = ContinuousClock.now
    private var current: PilotObservation?
    private var frameCount = 0
    private(set) var sentFrames = 0

    @Published private(set) var phase: Phase = .linking
    @Published private(set) var result: Mark?
    @Published private(set) var marker = ""
    @Published private(set) var count = 0
    @Published private(set) var progress: PilotProgress
    @Published private(set) var previousInterrupted = false
    @Published private(set) var hidden = false
    @Published private(set) var returned = false
    private(set) var outcome: PilotCommand.Outcome?
    var hasFrame: Bool { frameCount > 0 }
    var deadline: ContinuousClock.Instant { started + .seconds(PilotGrant.lifetime) }
    private var active: Bool { phase != .ended && pendingEnd == nil && !Task.isCancelled && .now < deadline }
    private var foreground: Bool { UIApplication.shared.applicationState == .active }
    private weak var presentation: UIViewController?
    private let dismissed: () -> Void

    init?(target: PilotTarget?, steps: [String], offer: TapTicket.Offer,
          journal: Journal, reportDelay: Duration = .seconds(12), dismissed: @escaping () -> Void) {
        let instructions = steps.compactMap(LocalStep.init)
        guard steps.count == instructions.count else { return nil }
        if let target {
            guard !steps.isEmpty || target.canShare else { return nil }
        } else {
            guard PilotFeatures.roaming, steps.isEmpty else { return nil }
        }
        progress = PilotProgress(started: started)
        self.offer = offer
        self.target = target
        self.steps = instructions
        self.journal = journal
        self.reportDelay = reportDelay
        self.dismissed = dismissed
    }

    func present() -> Bool {
        var top = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?.keyWindow?.rootViewController
        while let next = top?.presentedViewController { top = next }
        guard let top, top.viewIfLoaded?.window != nil, !top.isBeingDismissed else { return false }
        let sheet = UIHostingController(rootView: PilotView(pilot: self))
        sheet.modalPresentationStyle = .fullScreen
        sheet.isModalInPresentation = true
        presentation = sheet
        top.present(sheet, animated: true) { [weak self] in self?.start() }
        return true
    }

    private func log(_ code: Mark) {
        let elapsed = started.duration(to: .now).components
        // Refresh the host on dismissal, outside the time-critical exchange.
        let ms = Int(elapsed.seconds) * 1000 + Int(elapsed.attoseconds / 1_000_000_000_000_000)
        journal.add(Entry(code, ms: ms), notify: false)
    }

    private func start() {
        guard active, worker == nil else { return }
        previousInterrupted = journal.pilotStarted()
        live.begin(progress) { [weak self] in self?.stop() }
        log(remote ? .pilotRemote : .pilotLocal)
        if roaming { log(.pilotAutomatic) }
        timer = Task { [weak self, deadline] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            self?.stop(.pilotTimeout)
        }
        worker = Task { [weak self] in
            guard let self else { return }
            do {
                let pipe = try await PilotWire.accept(self.offer) { [weak self] code in self?.marker = code }
                guard self.active else { pipe.close(); return }
                self.wire = pipe
                let greeting = try await pipe.next(until: .now + .seconds(5))
                guard greeting == .directReady, self.foreground else {
                    self.stop(greeting == .ready ? .pilotVersion : .pilotLost)
                    return
                }
                self.marker = ""
                self.log(.pilotLinked)
                if let target = self.target { try pipe.send(.select(target, self.reading)) }
                else { try pipe.send(.automatic) }
                if self.remote { try await self.serve() }
                else {
                    self.beginWork(.working)
                    try await self.runLocal()
                }
            } catch { self.fail(error) }
        }
    }

    // Normally begin after registration. Only a rejected optional VM
    // wake can require the foreground handoff before registration.
    private func showProgress(_ phase: PilotRequestLifecycle.Phase) {
        var limit = deadline
        if UIApplication.shared.applicationState == .background {
            let now = ContinuousClock.now
            limit = now + .seconds(work.timeLeft(before: deadline))
        }
        progress.update(phase, deadline: limit)
        live.update(progress)
        work.update(progress)
    }

    private func beginWork(_ phase: PilotRequestLifecycle.Phase) {
        progress.update(phase, deadline: deadline)
        live.update(progress)
        work.begin(progress) { [weak self] event in
            guard let self, self.phase != .ended else { return }
            switch event {
            case .pilotProcessing:
                self.live.handoff()
                self.log(event)
            case .pilotGrace, .pilotDeclined, .pilotTimeReported: self.log(event)
            case .pilotProcessingExpired, .pilotGraceExpired, .pilotTimeUnavailable:
                self.log(event)
                self.stop(.backgroundEnded)
            default: self.stop(event)
            }
        }
    }

    private func fail(_ error: Error) {
        guard phase != .ended else { return }
        if let pendingEnd, pendingEnd != .pilotEnd { stop(pendingEnd); return }
        if case LinkFailure.stopped(let code) = error {
            if code == .unpaired { _ = PairingVault.forget() }
            stop(code)
        } else if case TapFault.timeout = error { stop(.pilotTimeout) }
        else { stop(session != nil && !exchanging ? .pilotConnection : .pilotLost) }
    }

    private func serve() async throws {
        guard let record = PairingVault.load() else { throw LinkFailure.stopped(.noPairing) }
        let connection = GadgetSession(record: record, roaming: roaming, pilot: { [weak self] command in
            guard let self else { return .refused }
            do { return try await self.execute(command) }
            catch {
                guard self.active else { return .refused }
                let reason: Mark
                if case LinkFailure.stopped(let mark) = error { reason = mark }
                else if case TapFault.timeout = error { reason = .pilotTimeout }
                else { reason = .pilotLost }
                self.beginFinalReply(reason)
                if self.inDoubt { return .interrupted(.unknown) }
                switch reason {
                case .pilotOwnerRequired: return .ownerRequired
                case .pilotTooLittleTime: return .timeLimit
                case .pilotNoField: return .interrupted(.field)
                case .pilotUnsafe: return .interrupted(.screen)
                case .pilotStale, .pilotSlow: return .interrupted(.stale)
                case .pilotTimeout: return .interrupted(.timeout)
                case .pilotUnknown: return .interrupted(.unknown)
                default: return .interrupted(.stopped)
                }
            }
        })
        session = connection
        try await connection.run { [weak self] mark in
            guard let self, self.active else { return }
            switch mark {
            case .wakeUnavailable where self.roaming:
                guard self.foreground, self.phase == .linking, self.openingMuse == nil else {
                    self.stop(.pilotLeft)
                    return
                }
                self.log(mark)
                self.log(.pilotOpenForConnection)
                self.beginWork(.working)
                self.showMuse()
                return
            case .live:
                let alreadyOpening = self.roaming && self.openingMuse != nil
                guard self.foreground || alreadyOpening else { self.stop(.pilotLeft); return }
                if alreadyOpening { self.showProgress(.waiting) }
                else { self.beginWork(.waiting) }
                self.phase = .waiting
                self.log(.pilotReady)
                if self.roaming && !alreadyOpening { self.showMuse() }
                return
            case .pilotSent:
                self.sentFrames += 1
                self.log(mark)
                self.showProgress(.working)
                return
            default: break
            }
            self.log(mark == .refused ? .pilotRejected : mark)
        }
        let reason = pendingEnd ?? .pilotEnd
        pendingEnd = nil
        stop(reason)
    }

    // Wait for both the Runner acknowledgement and the OS background
    // transition. A request arriving during activate() must not skip either.
    private func showMuse() {
        guard let wire, foreground, active, openingMuse == nil else { stop(.pilotLost); return }
        work.prepareGrace()
        openingMuse = Task { [weak self] in
            guard let self, self.active else { return }
            guard self.foreground else { self.stop(.pilotLeft); return }
            do {
                self.activationPending = true
                try wire.send(.showMuse)
                let answer = try await wire.next(until: min(self.deadline, .now + .seconds(15)))
                guard self.active else { return }
                guard answer == .museReady else {
                    self.stop(answer == .appUnavailable ? .pilotAppUnavailable : .pilotWrongSource)
                    return
                }
                self.activationPending = false
                self.museReady = true
                self.log(.pilotMuseReady)
                if self.phase == .waiting { self.showProgress(.waiting) }
                self.watchForExit()
            } catch {
                if !Task.isCancelled { self.fail(error) }
            }
        }
    }

    private func runLocal() async throws {
        _ = try await execute(.screen)
        for step in steps {
            repeat {
                guard active, let view = current else { return }
                let motion: PilotMotion
                var expected: PilotElement?
                switch step {
                case .find(let word):
                    guard !ActionReview.requiresOwner(word) else { stop(.pilotOwnerRequired); return }
                    let choice = view.locate(word)
                    guard let point = choice.point else { stop(.pilotNoMatch); return }
                    expected = choice.element
                    log(.pilotPoint)
                    motion = .tap(point)
                case .gesture(let gesture): motion = gesture
                }
                _ = try await self.step(.act(view.frame, motion), expected: expected)
                guard active else { return }
                if current?.refreshed == true {
                    // Only a new, unambiguous label match may replace a stale tap.
                    guard case .find = step else { stop(.pilotStale); return }
                }
            } while current?.refreshed == true
            guard current?.changed == true else { stop(.pilotUnchanged); return }
        }
        stop(.pilotDone)
    }

    private var behindTarget: Bool {
        direct && work.running && UIApplication.shared.applicationState == .background
    }

    private var awaitingMuseInBackground: Bool {
        canStartFromMuse && askingMuse && work.running && UIApplication.shared.applicationState == .background
    }

    /// Only images returned to the remote client advance its element map.
    /// Intermediate path observations remain inside the two local processes.
    private func execute(_ command: PilotCommand) async throws -> PilotReply {
        guard active else { return .refused }
        if case .finish = command { log(.pilotFinishRequested) }
        let reply: PilotReply
        if let pendingAction {
            guard command == .screen else {
                log(.pilotPendingBlocked)
                return .inputPending
            }
            log(.pilotCollect)
            reply = try await collect(pendingAction)
        } else {
            switch command {
            case .ownerRequired: throw LinkFailure.stopped(.pilotOwnerRequired)
            case .element(let key, let id):
                guard let view = current, view.frame == key,
                      let item = view.details?.elements.first(where: { $0.id == id }) else { return .refused }
                reply = try await single(.act(key, .tap(item.center)), expected: item)
            case .act, .open: reply = try await single(command)
            case .path(let key, let path):
                reply = try await navigate(path, from: key)
            default:
                reply = try await step(command)
            }
        }
        guard case .image(var image) = reply, remote else { return reply }
        switch command {
        case .screen, .open: lastPublished = nil
        default: break
        }
        let items = image.details?.elements ?? []
        image.delta = PilotDelta(current: items, previous: lastPublished)
        let remaining = work.timeLeft(before: deadline)
        image.secondsLeft = Int(remaining)
        image.inputWindow = PilotBudget.inputWindow(remaining: remaining,
                                                    frameAge: observed.duration(to: .now) / .seconds(1))
        lastPublished = items
        return .image(image)
    }

    // Both activation and committed inputs can block on animations longer
    // than an SDK request. Only the Runner's acknowledgement allows polling.
    // Keep one operation, never replay it or extend the session.
    private func single(_ command: PilotCommand, expected: PilotElement? = nil) async throws -> PilotReply {
        guard roaming else { return try await step(command, expected: expected) }
        let action = PilotPendingAction { [weak self] in
            guard let self else { throw TapFault.stopped }
            return try await self.step(command, expected: expected)
        }
        pendingAction = action
        return try await collect(action)
    }

    private func collect(_ action: PilotPendingAction) async throws -> PilotReply {
        let reply = try await action.wait(interval: reportDelay) { [weak self] in
            guard let self, self.active else { throw TapFault.stopped }
            guard self.inDoubt || self.activatingTarget else { return false }
            guard self.work.timeLeft(before: self.deadline) > 2 else {
                throw LinkFailure.stopped(.pilotTooLittleTime)
            }
            return true
        }
        guard active else { throw TapFault.stopped }
        if case .inputPending = reply {
            log(.pilotInputPending)
        } else {
            pendingAction = nil
            if case .image(let image) = reply {
                guard behindTarget else { throw LinkFailure.stopped(.pilotFocusLost) }
                // A delayed collection must never publish an expired result
                // or imply that the original input was skipped.
                guard .now < observed + .seconds(PilotBudget.frameWindow) else {
                    throw LinkFailure.stopped(image.changed == nil ? .pilotSlow : .pilotUnknown)
                }
            }
        }
        return reply
    }

    private func navigate(_ path: PilotPath, from key: String) async throws -> PilotReply {
        guard var image = current, key == image.frame, phase == .thinking, behindTarget else { return .refused }
        guard !path.labels.contains(where: ActionReview.requiresOwner) else {
            throw LinkFailure.stopped(.pilotOwnerRequired)
        }
        let until = min(deadline, .now + .seconds(PilotBudget.pathSeconds))
        var completed = 0
        var reason = PilotPathResult.Reason.complete
        image.beginPath()
        log(.pilotPath)
        for label in path.labels {
            guard active, behindTarget else { throw LinkFailure.stopped(.pilotFocusLost) }
            guard work.canConfirm(before: until) else { reason = .time; break }
            let choice = image.locate(label)
            guard !ActionReview.singleStepOnly(label), choice.element?.role != .field,
                  choice.element?.role != .toggle else { reason = .manual; break }
            guard let point = choice.point else { reason = choice.failure; break }
            guard case .image(let next) = try await step(.act(image.frame, .tap(point)),
                                                         expected: choice.element, until: until) else {
                reason = .stale
                break
            }
            image = next
            if next.refreshed { reason = .stale; break }
            guard next.changed == true else { reason = .unchanged; break }
            completed += 1
        }
        if reason != .complete { log(.pilotPathStopped) }
        showProgress(.working)
        image.path = PilotPathResult(completed: completed, reason: reason)
        return .image(image)
    }

    /// A concrete input always consumes the latest image. No remote command
    /// or local batch may carry a target through a screen transition.
    private func step(_ command: PilotCommand, expected: PilotElement? = nil,
                      until: ContinuousClock.Instant? = nil) async throws -> PilotReply {
        guard active else { return .refused }
        // Muse may decline or request clarification without opening the
        // target. After capture, even a finish must name the current image.
        if case .finish(let key, let conclusion) = command {
            let before = phase == .waiting && !direct && !hasFrame && key == nil && conclusion?.beforeScreen == true
            let after = phase == .thinking && behindTarget && key != nil && key == current?.frame
            guard before || after else { log(.pilotInvalid); return .refused }
            outcome = conclusion
            switch conclusion {
            case .complete: log(.pilotReportedComplete)
            case .uncertain: log(.pilotReportedUncertain)
            case .declined: log(.pilotReportedDeclined)
            case .needsConfirmation: log(.pilotNeedsConfirmation)
            case nil: break
            }
            beginFinalReply(.pilotEnd)
            return .finished
        }
        var fromMuse = false
        if roaming && !direct {
            if command == .screen { return .chooseApp }
            guard phase == .waiting, case .open(nil, _) = command else { log(.pilotInvalid); return .refused }
            let end = min(deadline, .now + .seconds(16))
            while active && (!museReady || !awaitingMuseInBackground) && .now < end {
                try await Task.sleep(for: .milliseconds(50))
            }
            guard museReady, awaitingMuseInBackground else { throw LinkFailure.stopped(.pilotWrongSource) }
            fromMuse = true
        } else if !direct, phase == .waiting, command == .screen, !foreground {
            // The first command can arrive mid-transition. Wait for a
            // stable host state. Only the runner can verify the source app.
            let end = min(deadline, .now + .seconds(24))
            if !canStartFromMuse { log(.pilotWaiting) }
            // An inactive transition may last several seconds on a cold
            // launch. Do not switch to the old foreground-only wait halfway.
            while active && !foreground && !awaitingMuseInBackground && .now < end {
                try await Task.sleep(for: .milliseconds(90))
            }
            fromMuse = awaitingMuseInBackground
            guard foreground || fromMuse else { throw LinkFailure.stopped(.pilotReturnTimeout) }
        }
        guard active, direct ? behindTarget : (foreground || fromMuse) else { throw LinkFailure.stopped(.pilotLeft) }
        // Muse also receives unchanged observations to decide how to proceed.
        let packet: PilotPacket
        switch command {
        case .open(let key, let id):
            guard roaming, key == current?.frame, hasFrame == (key != nil),
                  PilotDestination.resolve(id) == id else { log(.pilotInvalid); return .refused }
            if hasFrame && .now >= observed + .seconds(PilotBudget.frameWindow) {
                throw LinkFailure.stopped(.pilotSlow)
            }
            guard work.canConfirm(before: deadline) else { throw LinkFailure.stopped(.pilotTooLittleTime) }
            if fromMuse { log(.pilotFromMuse) }
            currentApp = id
            log(.pilotOpen)
            showProgress(.working)
            packet = .open(key, id)
        case .screen:
            packet = fromMuse ? .captureFromMuse : .capture
            if fromMuse { log(.pilotFromMuse) }
            log(.pilotCapture)
            showProgress(.working)
        case .act(let key, let motion):
            guard let last = current, last.frame == key, motion.valid else {
                log(.pilotInvalid)
                return .refused
            }
            guard .now < observed + .seconds(PilotBudget.frameWindow) else { throw LinkFailure.stopped(.pilotSlow) }
            if remote { log(.pilotDecision) }
            if case .tap = motion { log(expected == nil ? .pilotCoordinateTap : .pilotElementTap) }
            showProgress(.working)
            if case .type = motion {
                guard roaming else { log(.pilotInvalid); return .refused }
                log(.pilotType)
            }
            if let path = motion.path, path.start != path.end {
                log(path.start.x != path.end.x ? .pilotHorizontal : .pilotSwipe)
            }
            guard work.canConfirm(before: until ?? deadline) else { throw LinkFailure.stopped(.pilotTooLittleTime) }
            packet = .perform(key, motion, expected: expected)
        default: log(.pilotInvalid); return .refused
        }
        let couldType = current?.canType == true
        current = nil
        phase = .reading
        let received = try await exchange(packet, until: until)
        let key: String, jpeg: Data, changed: Bool?, refreshed: Bool, words: [PilotWord]?
        var canType: Bool?
        var details: PilotDetails?
        switch received {
        case .preview(let id, let bytes, let didChange, let found, let editing, let metadata):
            if let metadata {
                guard PilotElement.allowed(metadata.elements) else { throw LinkFailure.stopped(.pilotLost) }
                details = metadata
                log(metadata.elements.isEmpty ? .pilotFallback : .pilotElements)
                if let issue = metadata.fieldIssue { log(issue.mark) }
                if let typing = metadata.typing {
                    switch typing {
                    case .ready: log(.pilotFieldReady)
                    case .waiting: log(.pilotFieldPending)
                    case .noKeyboard: log(.pilotKeyboardMissing)
                    case .unavailable: log(.pilotFieldUnverified)
                    }
                }
                if let typed = metadata.typed {
                    log(typed == .matched ? .pilotTypedMatch : typed == .different ? .pilotTypedOther : .pilotTypedUnknown)
                }
            }
            canType = editing
            guard (didChange != nil) == inDoubt else { throw LinkFailure.stopped(.pilotLost) }
            (key, jpeg, changed, refreshed, words) = (id, bytes, didChange, false, found)
        case .refreshed(let id, let bytes, let nearby, let found, let metadata):
            guard case .perform(_, let motion, _) = packet, !inDoubt else { throw LinkFailure.stopped(.pilotLost) }
            log(nearby ? .pilotRefreshNear : .pilotRefreshGlobal)
            if roaming { canType = false }
            if let metadata {
                guard PilotElement.allowed(metadata.elements), metadata.typed == nil, !metadata.allowHints
                else { throw LinkFailure.stopped(.pilotLost) }
                if let typing = metadata.typing {
                    guard case .type = motion, roaming, couldType, typing == .ready, metadata.fieldIssue == nil
                    else { throw LinkFailure.stopped(.pilotLost) }
                    canType = true
                    log(.pilotFieldReady)
                }
                if let issue = metadata.fieldIssue { log(issue.mark) }
                details = metadata
            }
            (key, jpeg, changed, refreshed, words) = (id, bytes, nil, true, found)
        case .appUnavailable: throw LinkFailure.stopped(.pilotAppUnavailable)
        case .ownerRequired: throw LinkFailure.stopped(.pilotOwnerRequired)
        case .noField: throw LinkFailure.stopped(.pilotNoField)
        case .fieldRejected(let issue):
            log(issue.mark)
            throw LinkFailure.stopped(.pilotNoField)
        case .blocked(let block, let opening, let keyboard):
            if case .open = packet, block == .unstable, let opening { log(opening.mark) }
            if block == .keyboardMask, let keyboard { log(keyboard.mark) }
            log(block.mark)
            throw LinkFailure.stopped(.pilotUnsafe)
        case .unsafeScreen: throw LinkFailure.stopped(.pilotUnsafe)
        case .changedScreen: throw LinkFailure.stopped(.pilotStale)
        case .leftApp: throw LinkFailure.stopped(.pilotFocusLost)
        case .wrongSource: throw LinkFailure.stopped(.pilotWrongSource)
        case .expired: throw LinkFailure.stopped(.pilotSlow)
        default: throw LinkFailure.stopped(.pilotLost)
        }
        guard active, behindTarget else { throw LinkFailure.stopped(.pilotLeft) }
        guard key.count == 12, jpeg.count <= PilotFrame.maximum, UIImage(data: jpeg) != nil else {
            throw LinkFailure.stopped(.pilotLost)
        }
        if details?.reduced == true { log(.pilotReduced) }
        inDoubt = false
        if frameCount == 0 { log(.pilotDirect) }
        frameCount += 1
        if let changed {
            count += 1
            log(changed ? .pilotChanged : .pilotUnchanged)
        }
        log(.pilotFrame)
        showProgress(.working)
        phase = .thinking
        observed = .now
        watchForExit()
        // The runner read this exact masked JPEG while the target was in
        // front. Never perform a second background Vision pass here.
        if let words {
            guard PilotWord.checked(words) != nil else { throw LinkFailure.stopped(.pilotLost) }
        } else if details?.elements.isEmpty == false {
            // A sanitized control list can replace OCR.
        } else if remote {
            log(.pilotImageOnly)
        } else if reading.needsText(after: count), changed != false {
            throw LinkFailure.stopped(.pilotOCRTimeout)
        }
        let observation = PilotObservation(frame: key, jpeg: jpeg, words: words ?? [],
                                           remaining: nil, changed: changed,
                                           refreshed: refreshed, app: currentApp, canType: canType, details: details)
        current = observation
        return .image(observation)
    }

    /// Keep exactly one receive pending while the model thinks. An unsolicited
    /// exit ends the SDK connection immediately, even if no next command comes.
    private func watchForExit() {
        guard let wire else { return }
        watching = Task { [weak self, deadline] in
            do {
                let message = try await wire.next(until: deadline)
                if self?.pendingEnd != nil { return message }
                if let self, let reason = message.stopWhileWatching(exchanging: self.exchanging) {
                    self.stop(reason)
                }
                return message
            } catch {
                if self?.pendingEnd == nil && self?.exchanging != true {
                    self?.stop(.now >= deadline ? .pilotTimeout : .pilotLost)
                }
                throw error
            }
        }
    }

    private func exchange(_ packet: PilotPacket, until: ContinuousClock.Instant?) async throws -> PilotPacket {
        guard active, let wire, !exchanging else { throw TapFault.lost }
        if !direct {
            if roaming || packet == .captureFromMuse {
                guard awaitingMuseInBackground else { throw LinkFailure.stopped(.pilotLeft) }
                leftForTarget = true
            } else {
                guard packet == .capture, foreground else { throw LinkFailure.stopped(.pilotLeft) }
            }
            try work.requireTime()
            direct = true
        }
        exchanging = true
        defer { exchanging = false }
        if case .open = packet { activationPending = true }
        try wire.send(packet)
        let end = min(until ?? deadline, .now + .seconds(PilotBudget.exchangeSeconds))
        var next: PilotPacket
        if let waiting = watching {
            watching = nil
            let timeout = Task {
                do { try await Task.sleep(until: end, clock: .continuous) } catch { return }
                wire.close(TapFault.timeout)
            }
            defer { timeout.cancel() }
            next = try await waiting.value
        } else {
            next = try await wire.next(until: end)
        }
        if case .open = packet {
            defer { activatingTarget = false }
            var readBy = end
            let available = work.timeLeft(before: deadline)
            let budgetEnd = min(deadline, .now + .seconds(available)) - .seconds(2)
            func receive(until limit: ContinuousClock.Instant) async throws -> PilotPacket {
                do { return try await wire.next(until: min(limit, budgetEnd)) }
                catch TapFault.timeout where budgetEnd <= limit && .now >= budgetEnd {
                    // Do not report an exhausted iOS allowance as a wire stall.
                    throw LinkFailure.stopped(.pilotTooLittleTime)
                }
            }
            // The wire and launch preflight must finish on time. Only a
            // confirmed activation can span requests, without marking a
            // gesture committed. Bound the first capture independently.
            if next == .activating {
                guard roaming, pendingAction != nil else { throw LinkFailure.stopped(.pilotLost) }
                activatingTarget = true
                log(.pilotActivating)
                guard available > 2 else { throw LinkFailure.stopped(.pilotTooLittleTime) }
                next = try await receive(until: budgetEnd)
                readBy = .now + .seconds(PilotBudget.exchangeSeconds)
            }
            guard next == .appReady else {
                if next == .appUnavailable || next == .leftApp || next == .expired { return next }
                throw LinkFailure.stopped(.pilotLost)
            }
            activationPending = false
            log(.pilotAppReady)
            showProgress(.working)
            next = try await receive(until: readBy)
        }
        if case .perform = packet, next == .prepared {
            guard active, behindTarget, .now < end else { throw LinkFailure.stopped(.pilotLeft) }
            // Reserve time for input return and the next stable image.
            // This is an estimate, so expiry after commit is still unknown.
            guard work.canConfirm(before: end) else {
                throw LinkFailure.stopped(.pilotTooLittleTime)
            }
            // No UI updates or disk writes before the time-limited commit.
            try wire.send(.commit)
            inDoubt = true
            log(.pilotCheck)
            log(.pilotCommit)
            // Only a committed, pollable input can wait beyond one exchange.
            // The next screenshot still has its own bounded read window.
            let returnedBy = pendingAction == nil ? end : deadline - .seconds(2)
            next = try await wire.next(until: returnedBy)
            // A commit still has local safety checks before XCTest. Never
            // use this diagnostic to infer success or authorize a retry.
            if next == .dispatching {
                log(.pilotDispatching)
                next = try await wire.next(until: returnedBy)
            }
            if case .blocked = next { return next }
            guard next == .inputReturned else {
                throw LinkFailure.stopped(next == .leftApp ? .pilotFocusLost : .pilotLost)
            }
            guard active else { throw TapFault.stopped }
            log(.pilotInputReturned)
            let readBy = min(returnedBy, .now + .seconds(PilotBudget.exchangeSeconds))
            next = try await wire.next(until: readBy)
        }
        return next
    }

    func hiddenForSwitcher() {
        hidden = true
        if pendingEnd == nil && phase == .waiting && !direct { work.prepareGrace() }
    }

    func leave() {
        hidden = true
        guard phase != .ended else { return }
        work.enteredBackground()
        guard pendingEnd == nil else { return }
        if direct {
            leftForTarget = true
            showProgress(.working)
            return
        }
        guard !askingMuse else { return }
        let openingForConnection = roaming && phase == .linking && openingMuse != nil
        guard phase == .waiting || openingForConnection else { stop(.pilotLeft); return }
        askingMuse = true
        log(.pilotHandoff)
        do {
            try work.requireTime()
            showProgress(openingForConnection ? .working : .waiting)
        } catch { stop(.backgroundEnded) }
    }

    func resume() {
        hidden = false
        guard phase != .ended, foreground else { return }
        if .now >= deadline { stop(.pilotTimeout); return }
        // The session view and the host can report the same activation. Only
        // revoke after the initial switch has actually taken place.
        if direct {
            if leftForTarget || frameCount > 0 { stop(.pilotStopped) }
            return
        }
        if askingMuse {
            if roaming { stop(.pilotStopped); return }
            askingMuse = false
            returned = true
            work.releaseGrace()
            showProgress(.waiting)
            log(.pilotReturned)
        }
    }

    /// A terminal reply gets one send on the existing connection. The Runner
    /// and its observation are revoked before the transport can suspend.
    private func beginFinalReply(_ reason: Mark) {
        pendingEnd = reason
        revokeRunner()
        let now = ContinuousClock.now
        let allowance = UIApplication.shared.applicationState == .background ? work.timeLeft(before: deadline) : 2
        let until = min(deadline, now + .seconds(min(2, allowance)))
        replyTimer = Task { [weak self] in
            do { try await Task.sleep(until: until, clock: .continuous) } catch { return }
            self?.stop(reason == .pilotEnd ? .pilotConnection : reason)
        }
    }

    private func revokeRunner() {
        marker = ""
        current = nil
        currentApp = nil
        lastPublished = nil
        try? wire?.send(.cancel)
        wire?.close()
        wire = nil
        pendingAction?.cancel()
        pendingAction = nil
        openingMuse?.cancel()
        openingMuse = nil
        watching?.cancel()
        watching = nil
    }

    func stop(_ reason: Mark = .pilotStopped) {
        guard phase != .ended else { return }
        // A pre-screen finish already ended the wait, even if its reply was lost.
        let interruptedWait = phase == .waiting && pendingEnd != .pilotEnd && reason.interruptsWait
        phase = .ended
        // XCTest can end the process on a failed activate() before the
        // Runner can report the reason. Record both the transport loss and
        // the missing acknowledgement. Never infer "not installed".
        let lostOpening = activationPending && reason == .pilotLost
        result = inDoubt ? .pilotUnknown : (lostOpening ? .pilotAppUnavailable : reason)
        if pendingEnd != nil { log(.pilotReplyUnconfirmed) }
        pendingEnd = nil
        replyTimer?.cancel()
        replyTimer = nil
        revokeRunner()
        if reason == .pilotFocusLost && roaming && !direct { log(.pilotBeforeOpen) }
        log(reason)
        if lostOpening { log(.pilotAppUnavailable) }
        if inDoubt { log(.pilotUnknown) }
        journal.pilotEnded(interruptedWait: interruptedWait)
        session?.close()
        session = nil
        worker?.cancel()
        worker = nil
        timer?.cancel()
        timer = nil
        let dismissing = live.finish(expired: reason.outOfTime)
        work.finish(success: reason == .pilotDone || reason == .pilotEnd, expired: reason.outOfTime,
                    dismissing: reason == .backgroundEnded ? nil : dismissing)
    }

    func close() {
        stop()
        presentation?.dismiss(animated: true)
        dismissed()
    }
}

private extension PilotBlock {
    var mark: Mark {
        switch self {
        case .systemAlert: .pilotSystemAlert
        case .appAlert: .pilotAppAlert
        case .secureField: .pilotSecureField
        case .keyboardMask: .pilotKeyboardMask
        case .image: .pilotImageFailed
        case .unstable: .pilotUnstable
        }
    }
}

private extension PilotOpeningTimeout {
    var mark: Mark {
        switch self {
        case .noSample: .pilotNoSample
        case .oneSample: .pilotOneSample
        case .geometryChanged: .pilotGeometryChanged
        case .largeChange: .pilotLargeChange
        case .needsConfirmation: .pilotNeedsSample
        case .finalReview: .pilotFinalReview
        }
    }
}

private extension PilotKeyboardIssue {
    var mark: Mark {
        switch self {
        case .query: .pilotKeyboardQuery
        case .geometry: .pilotKeyboardGeometry
        case .inspection: .pilotPanelInspection
        case .panel: .pilotInputPanel
        case .uncovered: .pilotUncoveredKey
        case .visibilityChanged: .pilotKeyboardVisibility
        case .positionChanged: .pilotKeyboardMoved
        case .overlap: .pilotKeyboardOverlap
        }
    }
}

private extension PilotFieldIssue {
    var mark: Mark {
        switch self {
        case .missing: .pilotFieldMissing
        case .ambiguous: .pilotFieldAmbiguous
        case .changed: .pilotFieldChanged
        case .expired: .pilotFieldExpired
        }
    }
}
