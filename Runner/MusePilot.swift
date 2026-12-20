import OSLog
import XCTest
import UIKit

/// A visible, owner-started UI test. The runner has no Muse credentials,
/// network service, action URL, persistent pairing or background startup.
final class MusePilot: XCTestCase {
    @MainActor func testSelectedApplication() async throws {
        // Settings cannot record a launch that never reaches it. Keep these
        // system log messages literal, with no identifiers or launch data.
        let startup = Logger(subsystem: "MuseMouse", category: "RunnerStartup")
        startup.notice("R01")
        continueAfterFailure = false
        guard let hostID = PilotTarget.runnerHost else {
            startup.error("R02")
            throw TapFault.invalid
        }
        let ticket = TapTicket()
        let host = XCUIApplication(bundleIdentifier: hostID)
        host.launchEnvironment[PilotBox.offerKey] = ticket.offer()
        host.launchEnvironment[PilotFeatures.key] = "1"
        host.launchEnvironment[PilotFeatures.roamingKey] = "1"
        startup.notice("R03")
        host.launch()
        startup.notice("R04")
        let predicate = NSPredicate(format: "identifier BEGINSWITH %@", PilotBox.prefix)
        let badge = host.descendants(matching: .any).matching(predicate).firstMatch
        let deadline = ContinuousClock.now + .seconds(TapTicket.lifetime)
        PilotRecognition.prepare()
        while !Task.isCancelled, .now < deadline, host.state == .runningForeground {
            if badge.exists, let wire = try? PilotWire.connect(marker: badge.identifier, ticket: ticket) {
                defer { wire.close() }
                do {
                    try wire.send(.directReady)
                    switch try await wire.next(until: .now + .seconds(6)) {
                    case .select(let selected, let reading):
                        try await WindowTest(host: host, selected: selected, wire: wire, reading: reading).run()
                    case .automatic:
                        guard PilotTarget.museIdentifier != nil else { return }
                        try await WindowTest(host: host, selected: nil, wire: wire, reading: .hints).run()
                    default: return
                    }
                } catch {
                    // The host owns the session log. Close without retrying any gesture.
                    return
                }
                return
            }
            try await Task.sleep(for: .milliseconds(280))
        }
    }
}

@MainActor private final class WindowTest {
    private let host: XCUIApplication
    private var target: XCUIApplication
    private let roaming: Bool
    private var following = false
    private var waitingInMuse = false
    private var field: Editor?
    // A system permission dialog can cover a still-foreground application.
    // Inspect only the presence of alerts, never their text or responses.
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private let wire: PilotWire
    private let end = ContinuousClock.now + .seconds(PilotGrant.lifetime)
    private var grant = PilotGrant()
    private let reading: PilotReading
    private var recognition: PilotRecognition?
    private var pendingReview: PilotRecognition?
    private var last: PilotFrame?
    private var left = false
    private var index = PilotElementIndex()
    private var elements: [PilotElement] = []
    private var lastWords: [PilotWord] = []
    private var appScope = "selected"

    init(host: XCUIApplication, selected: PilotTarget?, wire: PilotWire, reading: PilotReading) {
        self.reading = reading
        self.host = host
        roaming = selected == nil
        target = selected.map { XCUIApplication(bundleIdentifier: $0.rawValue) } ?? host
        self.wire = wire
    }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private var authorized: Bool { !Task.isCancelled && !wire.closed && .now < end }
    private var visible: Bool { authorized && !left && target.state == .runningForeground }

    // Ordinary keyboards are masked in multi-app mode. A secure field or
    // an alert always stops the session, including after a navigation.
    private static let protected = [XCUIElement.ElementType.alert, .secureTextField]
    private static let blocked = NSPredicate(format: "elementType IN %@", protected.map(\.rawValue))
    private static let blockedSingle = NSPredicate(format: "elementType IN %@",
                                                    (protected + [.keyboard]).map(\.rawValue))

    private struct LostForeground: Error {}

    private func checkCapture() throws {
        guard following, !waitingInMuse, visible else { throw LostForeground() }
        if springboard.alerts.firstMatch.exists { throw PilotBlock.systemAlert }
        // Query all disallowed roles together. In single-app mode this
        // includes keyboards. Recheck the mask separately around capture.
        let predicate = roaming ? Self.blocked : Self.blockedSingle
        let blocked = target.descendants(matching: .any).matching(predicate).firstMatch
        if blocked.exists {
            switch blocked.elementType {
            case .secureTextField: throw PilotBlock.secureField
            case .keyboard: throw PilotBlock.keyboardMask
            default: throw PilotBlock.appAlert
            }
        }
        guard visible else { throw LostForeground() }
    }

    /// Keep the geometry check separate from the image. A keyboard that
    /// moved between queries invalidates the image or the pending gesture.
    private func keyboard() -> PilotKeyboard {
        let keyboards = target.keyboards.allElementsBoundByAccessibilityElement
        guard keyboards.isEmpty || (roaming && keyboards.count <= 4) else { return .invalid(.query) }
        var frames: [CGRect] = []
        for keyboard in keyboards {
            guard keyboard.exists else { return .invalid(.query) }
            frames.append(keyboard.frame)
        }
        let layout = frames.isEmpty ? PilotKeyboard.hidden : PilotKeyboard.layout(frames, in: target.frame)
        if (layout == .hidden || layout == .visible(1)), let issue = ScreenReview.panelIssue(in: target) {
            return .invalid(issue)
        }
        return layout
    }

    private struct Surface {
        let tabs: Bool
        let keyboard: PilotKeyboard
    }

    private func surface() throws -> Surface {
        try checkCapture()
        let tabs = target.tabBars.firstMatch.exists
        let layout = roaming ? keyboard() : .hidden
        guard visible else { throw LostForeground() }
        return Surface(tabs: tabs, keyboard: layout)
    }

    private struct Sampling {
        let opening: Bool
        let expectingKeyboard: Bool
        var earliest = ContinuousClock.now
        var adjacent: Surface?
        var stability = PilotFrame.Stability()

        var timeout: any Error {
            if let change = stability.keyboardChange { return change }
            if opening { return stability.openingTimeout }
            return PilotBlock.unstable
        }
    }

    private func read(_ sampling: inout Sampling,
                      until deadline: ContinuousClock.Instant) async throws -> PilotFrame.Sample? {
        if .now < sampling.earliest {
            sampling.adjacent = nil
            try await Task.sleep(until: min(sampling.earliest, deadline), clock: .continuous)
        }
        guard .now < deadline else { throw sampling.timeout }
        let started = ContinuousClock.now
        // Discard a transient, unusable sample. Start again with every
        // protection check, never retry a blocked surface or a gesture.
        for attempt in 0..<2 {
            if attempt > 0 { sampling.stability = PilotFrame.Stability() }
            let before = try sampling.adjacent ?? surface()
            sampling.adjacent = nil
            if let issue = before.keyboard.failure {
                guard attempt == 0, .now < deadline else { throw issue }
                continue
            }
            guard visible else { throw LostForeground() }
            guard .now < deadline else { throw sampling.timeout }
            sampling.earliest = (sampling.opening ? .now : started) + .milliseconds(150)
            let image = autoreleasepool {
                PilotFrame.sample(target.screenshot().image, tabBar: before.tabs, keyboardTop: before.keyboard.top)
            }
            guard visible else { throw LostForeground() }
            let after: Surface
            if sampling.opening {
                // During app opening, one live check between consecutive
                // captures can verify both sides. Never carry it over a wait.
                await Task.yield()
                after = try surface()
            } else {
                after = Surface(tabs: before.tabs, keyboard: keyboard())
            }
            if let issue = before.keyboard.mismatch(with: after.keyboard) {
                // Drop both the image and all prior stability evidence on
                // the first transition. Keep its reason until a valid sample.
                if sampling.stability.restart(after: issue, expectingKeyboard: sampling.expectingKeyboard) {
                    return nil
                }
                guard attempt == 0, .now < deadline else { throw issue }
                continue
            }
            guard before.tabs == after.tabs else { continue }
            if let image {
                if sampling.opening { sampling.adjacent = after }
                return image
            }
            if attempt == 1 { throw PilotBlock.image }
        }
        throw PilotBlock.keyboardMask
    }

    /// XCUIApplication may report foreground before the transition has
    /// finished. Never publish a half-scaled image, and never replace the
    /// frame that the observer chose to use while rechecking it.
    private func settled(_ point: PilotPoint? = nil, through finish: PilotPoint? = nil,
                         expectingKeyboard: Bool = false) async throws -> PilotFrame {
        let deadline = min(end, .now + .seconds(3))
        let keyboardDeadline = min(deadline, .now + .milliseconds(950))
        var sampling = Sampling(opening: roaming && last == nil, expectingKeyboard: expectingKeyboard)
        var local: PilotFrame?
        while .now < deadline {
            guard visible else { throw LostForeground() }
            guard let next = try await read(&sampling, until: deadline) else { continue }
            guard .now < deadline else { break }
            // A search sheet may look stable before its keyboard appears.
            let waiting = expectingKeyboard && next.keyboardTop == nil && .now < keyboardDeadline
            if sampling.stability.accept(next, around: point, through: finish), !waiting {
                let frame = try next.encoded()
                try checkCapture()
                guard .now < deadline else { break }
                if point == nil && local?.reviewJPEG != frame.reviewJPEG {
                    recognition?.cancel()
                    beginReading(frame)
                }
                return frame
            }
            recognition?.cancel()
            recognition = nil
            // Only the local example needs a head start on label recognition.
            if point == nil && reading.needsText(after: grant.inputs) {
                let frame = try next.encoded()
                local = frame
                beginReading(frame)
            }
        }
        guard visible else { throw LostForeground() }
        throw sampling.timeout
    }

    private func fail(_ reason: PilotPacket) async {
        guard !left else { return }
        try? wire.send(reason)
        _ = try? await wire.next(until: .now + .seconds(2))
    }

    private func position(_ point: PilotPoint, in window: CGRect) -> CGPoint {
        let offset = vector(point)
        return CGPoint(x: window.minX + offset.dx * window.width, y: window.minY + offset.dy * window.height)
    }

    /// A low caption must fall in the same, unique, hittable tab or text
    /// field as the actual contact above it. Never press the bottom edge.
    private func validContact(_ motion: PilotMotion, frame: PilotFrame) -> Bool {
        guard motion.valid, visible, let path = motion.path else { return false }
        if let top = frame.keyboardTop, CGFloat(max(path.start.y, path.end.y)) >= top * 1000 { return false }
        guard case .tap(let label) = motion, label.lowerControl else { return true }
        let window = target.frame
        var controls = target.tabBars.buttons.allElementsBoundByAccessibilityElement
        if roaming {
            controls += target.descendants(matching: .any).matching(Self.editable).allElementsBoundByAccessibilityElement
        }
        let candidates = controls.filter { control in
            let rect = control.frame
            return rect.contains(position(label, in: window)) && rect.contains(position(path.start, in: window)) &&
                control.isEnabled && control.isHittable
        }
        return candidates.count == 1 && visible
    }

    private static let editable = NSPredicate(format: "elementType IN %@", [
        XCUIElement.ElementType.textField.rawValue, XCUIElement.ElementType.searchField.rawValue,
        XCUIElement.ElementType.textView.rawValue
    ])

    // Keep the accessibility binding, never an index into a changing
    // result list. Values and labels are not part of the stored evidence.
    private struct Editor {
        let control: XCUIElement
        let role: XCUIElement.ElementType
        let identifier: String
        let rect: CGRect
        let point: PilotPoint
        let focused: Bool
        var identity: Int? { identifier.isEmpty ? nil : identifier.hashValue }
    }

    private func editors(in frame: PilotFrame) -> [Editor] {
        guard roaming, visible else { return [] }
        let window = target.frame
        guard window.width > 0, window.height > 0 else { return [] }
        let region = CGRect(x: window.minX, y: window.minY, width: window.width,
                            height: frame.visibleBottom * window.height)
        let controls = target.descendants(matching: .any).matching(Self.editable).allElementsBoundByAccessibilityElement
        // Avoid an unbounded series of synchronous accessibility calls.
        guard controls.count <= 12 else { return [] }
        return controls.compactMap { control in
            guard let state = try? control.snapshot(), state.isEnabled,
                  [.textField, .searchField, .textView].contains(state.elementType) else { return nil }
            let rect = state.frame.intersection(region)
            guard !rect.isEmpty, rect.midX.isFinite, rect.midY.isFinite, control.isHittable else { return nil }
            let point = PilotPoint(x: Int(((rect.midX - window.minX) / window.width * 1000).rounded()),
                                   y: Int(((rect.midY - window.minY) / window.height * 1000).rounded()))
            guard point.visible else { return nil }
            return Editor(control: control, role: state.elementType, identifier: state.identifier,
                          rect: rect, point: point, focused: state.hasFocus)
        }
    }

    private func visibleElements(_ review: ScreenReview, editors: [Editor]) -> [PilotElement] {
        let items = index.elements(review.samples, app: appScope)
        guard roaming, items.contains(where: { $0.role == .field }) else { return items }
        let window = target.frame
        return items.filter { item in
            guard item.role == .field else { return true }
            let point = position(item.center, in: window)
            let matches = editors.filter { $0.rect.contains(point) }
            let samples = review.samples.filter { $0.role == .field && $0.center == item.center }
            return matches.count == 1 && samples.count == 1 && matches[0].identity == samples[0].identity
        }
    }

    private enum FieldCheck { case tap, refresh, input, readback }

    // hasFocus may be false for a working search field. A conflicting
    // positive focus is a veto. A keyboard alone never selects an editor.
    private func resolve(_ prior: Editor, in editors: [Editor], for check: FieldCheck) throws(PilotFieldIssue) -> Editor {
        guard visible, !editors.isEmpty else { throw .missing }
        // Require the original accessibility binding even for a named
        // field. Another control can reuse an identifier when a sheet opens.
        guard prior.control.exists, let current = try? prior.control.snapshot(), current.isEnabled,
              current.elementType == prior.role, check == .tap || current.identifier == prior.identifier,
              prior.control.isHittable else { throw .changed }
        let matches = editors.filter {
            $0.role == current.elementType && $0.identifier == current.identifier
        }
        if !current.identifier.isEmpty, matches.count > 1 { throw .ambiguous }
        let bound = matches.filter { current.frame.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) }
        guard let candidate = bound.first else { throw .changed }
        guard bound.count == 1 else { throw .ambiguous }
        // A new observation may follow the same field as a sheet moves.
        // An input or its readback must use the point already reviewed.
        let point = check == .tap || check == .refresh ? candidate.point : prior.point
        let hit = position(point, in: target.frame)
        guard point.safe, candidate.rect.contains(hit) else { throw .changed }
        guard editors.filter({ $0.rect.contains(hit) }).count == 1,
              !editors.contains(where: { $0.focused && $0.control !== candidate.control }) else { throw .ambiguous }
        return candidate
    }

    /// Foreground changes must be requested explicitly over the live wire.
    /// No observations are allowed until activation returns for this app.
    private func activate(_ id: String, isMuse: Bool = false) throws -> Bool {
        let app = XCUIApplication(bundleIdentifier: id)
        guard app.state != .unknown, authorized, visible, !springboard.alerts.firstMatch.exists else { return false }
        following = false
        last = nil
        field = nil
        waitingInMuse = isMuse
        target = app
        appScope = id
        elements.removeAll()
        lastWords.removeAll()
        if !isMuse { try wire.send(.activating) }
        app.activate()
        following = true
        return visible
    }

    /// Leaving the expected app by hand revokes this session even when
    /// waiting for a first request in Muse. Never capture the chat itself.
    private func monitorTarget() async {
        while authorized {
            if following && !visible {
                left = true
                recognition?.cancel()
                try? wire.send(.leftApp)
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                wire.close()
                return
            }
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
        }
    }

    private func beginReading(_ frame: PilotFrame) {
        let required = reading.needsText(after: grant.inputs)
        guard required || reading == .hints else { return }
        recognition = PilotRecognition(frame.reviewJPEG, required: required)
    }

    private func labels() async -> [PilotWord]? {
        guard let scan = recognition else { return [] }
        defer { recognition = nil }
        return await scan.value()
    }

    func run() async throws {
        do { try await drive() }
        catch is LostForeground { await fail(.leftApp) }
        catch let stage as PilotOpeningTimeout { await fail(.blocked(.unstable, opening: stage)) }
        catch let issue as PilotKeyboardIssue { await fail(.blocked(.keyboardMask, keyboard: issue)) }
        catch let block as PilotBlock { await fail(.blocked(block)) }
        catch let issue as PilotFieldIssue { await fail(.fieldRejected(issue)) }
    }

    private func drive() async throws {
        let monitor = Task { await monitorTarget() }
        defer {
            monitor.cancel()
            recognition?.cancel()
            pendingReview?.cancel()
            grant.stop()
            last = nil
        }
        // Only the very next read may finish resolving a delayed keyboard.
        var pending: (anchor: Editor, until: ContinuousClock.Instant)?
        while authorized {
            let packet = try await wire.next(until: end)
            guard authorized, !left, packet != .cancel else { return }
            let delayed = pending
            pending = nil
            if roaming {
                switch packet {
                case .showMuse:
                    guard !following, host.state == .runningForeground, let id = PilotTarget.museIdentifier,
                          try activate(id, isMuse: true) else { await fail(.appUnavailable); return }
                    try wire.send(.museReady)
                    continue
                case .open(let key, let id):
                    guard following, visible, waitingInMuse == (last == nil),
                          grant.switchApp(key, to: id, now: now) else { await fail(.expired); return }
                    guard try activate(id) else { await fail(.appUnavailable); return }
                    try wire.send(.appReady)
                case .capture, .perform:
                    guard following, !waitingInMuse, last != nil else { await fail(.wrongSource); return }
                default: return
                }
            } else if packet == .captureFromMuse {
                // For a single app, Muse can only be the foreground source.
                guard last == nil, reading == .hints, let source = PilotTarget.museIdentifier,
                      host.state != .runningForeground, !springboard.alerts.firstMatch.exists,
                      XCUIApplication(bundleIdentifier: source).state == .runningForeground,
                      authorized else { await fail(.wrongSource); return }
                target.activate()
                following = true
            } else if last == nil {
                guard packet == .capture, host.state == .runningForeground else { await fail(.leftApp); return }
                target.activate()
                following = true
            }
            guard visible else { await fail(.leftApp); return }

            var tapped: Editor?
            var changed: Bool?
            var verification: PilotReadback?
            var typed: (Editor, String?, String)?
            switch packet {
            case .capture, .captureFromMuse, .open:
                pendingReview?.cancel()
                pendingReview = nil
                guard grant.accepts(.screen, now: now) else { await fail(.expired); return }
            case .perform(let key, let motion, let expected):
                guard let prior = last, grant.accepts(.act(key, motion), now: now) else {
                    await fail(.expired)
                    return
                }
                guard let point = motion.path?.start ?? field?.point else { await fail(.noField); return }
                let destination = motion.path?.end ?? point
                let before = try await settled(point, through: destination)
                guard let diff = prior.changes(from: before, around: point, through: destination)
                else { throw PilotBlock.image }
                if !diff.settled || prior.keyboardTop != before.keyboardTop {
                    // Never retry the previous coordinates. Return one fresh,
                    // stable observation for a completely new decision.
                    guard visible, let replacement = grant.replace(key, motion, now: now) else {
                        await fail(.changedScreen)
                        return
                    }
                    pendingReview?.cancel()
                    pendingReview = nil
                    let previous = field
                    field = nil
                    last = before
                    beginReading(before)
                    let words = await labels()
                    lastWords = words ?? []
                    guard visible else { await fail(.leftApp); return }
                    let review = ScreenReview(target, image: before)
                    if let block = review.block { throw block }
                    let fields = review.containsField || previous != nil ? editors(in: before) : []
                    elements = visibleElements(review, editors: fields)
                    var details = PilotDetails(elements: elements, reduced: before.reduced)
                    // A rejected type request has not spent the input. The
                    // peer must inspect this new image and decide again.
                    // Recheck the same editor at its reviewed location.
                    if case .type = motion, let previous, before.keyboardTop != nil,
                       before.keyboardTop == prior.keyboardTop {
                        do {
                            field = try resolve(previous, in: fields, for: .input)
                            details.typing = .ready
                        } catch { details.fieldIssue = error }
                    }
                    try checkCapture()
                    details.excludeDuplicates(in: review.samples)
                    try wire.send(.refreshed(replacement, before.jpeg, nearInput: diff.nearInput,
                                             words: words, details: details))
                    continue
                }
                // Finish the independent label check before authorizing a
                // gesture. It ran in parallel with the previous tool reply.
                if let scan = pendingReview {
                    pendingReview = nil
                    lastWords = await scan.value() ?? []
                }
                // This gate is local to XCTest and runs for every concrete
                // input, including coordinate taps and steps inside a path.
                let review = ScreenReview(target, image: before, from: point, through: destination)
                guard visible else { throw LostForeground() }
                if let block = review.block { throw block }
                if review.ownerRequired || ActionReview.closeToSensitiveText(lastWords, from: point, to: destination) {
                    await fail(.ownerRequired)
                    return
                }
                if let expected {
                    guard case .tap(let label) = motion, expected.center == label, elements.contains(expected),
                          review.reliable, index.elements(review.samples, app: appScope).contains(expected)
                    else { await fail(.changedScreen); return }
                } else if !review.reliable {
                    // A late tree cannot authorize a blind tap. Use a fresh
                    // masked OCR result or leave the gesture to the owner.
                    let scan = PilotRecognition(before.reviewJPEG, required: false)
                    guard let words = await scan.value(), !words.isEmpty, visible,
                          !ActionReview.closeToSensitiveText(words, from: point, to: destination)
                    else { await fail(.ownerRequired); return }
                }
                if roaming, case .tap = motion, expected == nil || expected?.role == .field || review.touchesField {
                    // A late snapshot can miss a coordinate hit. The live
                    // editor query is independent of that snapshot and OCR.
                    let touch = position(point, in: target.frame)
                    let candidates = editors(in: before)
                    let matches = candidates.filter { $0.rect.contains(touch) }
                    guard matches.count <= 1 else { throw PilotFieldIssue.ambiguous }
                    if matches.isEmpty && (expected?.role == .field || review.touchesField) {
                        throw PilotFieldIssue.missing
                    }
                    if let match = matches.first, !match.identifier.isEmpty,
                       candidates.filter({ $0.role == match.role && $0.identifier == match.identifier }).count > 1 {
                        throw PilotFieldIssue.ambiguous
                    }
                    if let expected, expected.role == .field, let match = matches.first {
                        let samples = review.samples.filter { $0.role == .field && $0.center == expected.center }
                        guard samples.count == 1, samples[0].identity == match.identity
                        else { throw PilotFieldIssue.changed }
                    }
                    if expected == nil || expected?.role == .field { tapped = matches.first }
                }
                let input: () -> Void
                if case .type(let text) = motion {
                    guard let field, before.keyboardTop != nil else { await fail(.noField); return }
                    try checkCapture()
                    let editor = try resolve(field, in: editors(in: before), for: .input)
                    typed = (editor, ScreenReview.value(of: editor.control), text)
                    // Only this element can receive input. XCTest also
                    // requires keyboard focus on it or a descendant.
                    input = { editor.control.typeText(text) }
                } else {
                    guard validContact(motion, frame: before) else { await fail(.unsafeScreen); return }
                    let start = target.coordinate(withNormalizedOffset: vector(point))
                    let finish = target.coordinate(withNormalizedOffset: vector(destination))
                    if case .tap = motion {
                        input = { start.tap() }
                    } else if abs(point.x - destination.x) >= 400 {
                        // A slow drag can settle back on the same page. Give long
                        // horizontal swipes a consistent release without extending
                        // the reviewed path or retrying an input.
                        input = {
                            start.press(forDuration: 0.08, thenDragTo: finish,
                                        withVelocity: XCUIGestureVelocity(rawValue: 900), thenHoldForDuration: 0)
                        }
                    } else {
                        input = { start.press(forDuration: 0.08, thenDragTo: finish) }
                    }
                }
                try checkCapture()
                // The host must still be able to approve this exact gesture.
                let cutoff = min(end, .now + .seconds(1.1))
                try wire.send(.prepared)
                guard try await wire.next(until: cutoff) == .commit else { return }
                let approved = before.keyboardTop.map(PilotKeyboard.visible) ?? .hidden
                if let issue = approved.mismatch(with: keyboard()) { throw issue }
                try checkCapture()
                guard .now < cutoff, grant.spend(key, motion, now: now) else { return }
                try wire.send(.dispatching)
                input()
                field = nil
                // An XCTest call returning is distinct from a screen change.
                // Report it before capturing, in case the host expires here.
                try wire.send(.inputReturned)
                guard visible else { await fail(.leftApp); return }
            default: return
            }

            let result = try await settled(expectingKeyboard: tapped != nil && last?.keyboardTop == nil)
            guard let token = grant.observe(now: now) else { await fail(.expired); return }
            if case .perform = packet, let last { changed = !last.matches(result) }
            let review = ScreenReview(target, image: result)
            guard visible else { throw LostForeground() }
            if let block = review.block { throw block }
            let fields = review.containsField || result.keyboardTop != nil || typed != nil ? editors(in: result) : []
            elements = visibleElements(review, editors: fields)
            var typing: PilotTyping?
            var issue: PilotFieldIssue?
            let refreshing = packet == .capture
            let prior = refreshing ? field ?? delayed?.anchor : tapped
            field = nil
            if let prior {
                if result.keyboardTop != nil {
                    let check: FieldCheck = tapped != nil || delayed != nil ? .tap : .refresh
                    do { field = try resolve(prior, in: fields, for: check) }
                    catch { issue = error }
                }
                if field != nil {
                    typing = .ready
                } else if let tapped, last?.keyboardTop == nil {
                    pending = (tapped, min(end, .now + .seconds(15)))
                    typing = .waiting
                } else {
                    typing = result.keyboardTop == nil ? .noKeyboard : .unavailable
                }
            } else if case .perform(_, .tap, _) = packet, roaming, result.keyboardTop != nil {
                // A button can present a keyboard for an unrelated field.
                typing = .unavailable
                issue = .missing
            }
            if let (anchor, before, text) = typed {
                verification = .unavailable
                do {
                    let editor = try resolve(anchor, in: fields, for: .readback)
                    verification = PilotReadback.compare(before: before, after: ScreenReview.value(of: editor.control), input: text)
                } catch { issue = error }
            }
            last = result
            let words: [PilotWord]?
            if reading == .hints && !elements.isEmpty {
                // The host can resolve named controls immediately. Keep
                // OCR in the Runner for the next input's safety check.
                pendingReview = recognition
                recognition = nil
                words = nil
            } else {
                words = await labels()
            }
            lastWords = words ?? []
            try checkCapture()
            if refreshing, let delayed, .now >= delayed.until {
                field = nil
                issue = .expired
                typing = .unavailable
            }
            var details = PilotDetails(elements: elements, typed: verification, typing: typing,
                                       fieldIssue: issue, reduced: result.reduced,
                                       allowHints: verification == nil && review.reliable && !review.containsField && result.keyboardTop == nil)
            details.excludeDuplicates(in: review.samples)
            try wire.send(.preview(token, result.jpeg, changed: changed, words: words,
                                   canType: roaming ? field != nil : nil, details: details))
            if changed == false && reading != .hints {
                _ = try? await wire.next(until: end)
                return
            }
        }
    }

    private func vector(_ point: PilotPoint) -> CGVector {
        CGVector(dx: CGFloat(point.x) / 1000.0, dy: CGFloat(point.y) / 1000.0)
    }
}
