import XCTest
import UIKit

/// A visible, owner-started UI test. The runner has no Muse credentials,
/// network service, action URL, persistent pairing or background startup.
final class MusePilot: XCTestCase {
    @MainActor func testSelectedApplication() async throws {
        continueAfterFailure = false
        guard let hostID = PilotTarget.runnerHost else { throw TapFault.invalid }
        PilotRecognition.prepare()
        let ticket = TapTicket()
        let host = XCUIApplication(bundleIdentifier: hostID)
        host.launchEnvironment[PilotBox.offerKey] = ticket.offer()
        host.launchEnvironment[PilotFeatures.key] = "1"
        host.launchEnvironment[PilotFeatures.roamingKey] = "1"
        host.launch()
        let predicate = NSPredicate(format: "identifier BEGINSWITH %@", PilotBox.prefix)
        let badge = host.descendants(matching: .any).matching(predicate).firstMatch
        let deadline = ContinuousClock.now + .seconds(TapTicket.lifetime)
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
    private struct FieldAnchor {
        let point: PilotPoint
        let identifier: String
        let role: XCUIElement.ElementType
    }
    private var field: FieldAnchor?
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
    private static let blocked = NSPredicate(format: "elementType IN %@", [
        XCUIElement.ElementType.alert.rawValue,
        XCUIElement.ElementType.secureTextField.rawValue
    ])

    private func clearForCapture() -> Bool {
        following && !waitingInMuse && visible && !springboard.alerts.firstMatch.exists &&
            !target.descendants(matching: .any).matching(Self.blocked).firstMatch.exists &&
            (roaming || !target.keyboards.firstMatch.exists) && visible
    }

    /// Keep the geometry check separate from the image. A keyboard that
    /// moved between queries invalidates the image or the pending gesture.
    private enum Keyboard: Equatable {
        case hidden, visible(CGFloat), invalid

        var top: CGFloat? {
            if case .visible(let top) = self { return top }
            return nil
        }
    }

    private func keyboard() -> Keyboard {
        let keyboard = target.keyboards.firstMatch
        guard keyboard.exists else { return .hidden }
        guard roaming else { return .invalid }
        let window = target.frame, frame = keyboard.frame
        guard window.height > 0, !frame.isEmpty, frame.minY.isFinite else { return .invalid }
        // Hardware keyboards may leave a software keyboard below the viewport.
        let top = frame.minY >= window.maxY ? 1 : (frame.minY - window.minY - 8) / window.height
        return (0.1...1).contains(top) ? .visible(top) : .invalid
    }

    private func read() -> PilotFrame? {
        guard clearForCapture() else { return nil }
        let tabs = target.tabBars.firstMatch.exists
        for _ in 0..<2 {
            let before = roaming ? keyboard() : .hidden
            guard before != .invalid, visible else { return nil }
            let image = autoreleasepool {
                PilotFrame(target.screenshot().image, tabBar: tabs, keyboardTop: before.top)
            }
            guard visible else { return nil }
            if before == keyboard() { return image }
            guard clearForCapture() else { return nil }
        }
        return nil
    }

    /// XCUIApplication may report foreground before the transition has
    /// finished. Never publish a half-scaled image, and never replace the
    /// frame that the observer chose to use while rechecking it.
    private func settled(_ point: PilotPoint? = nil, through finish: PilotPoint? = nil,
                         expectingKeyboard: Bool = false) async throws -> PilotFrame? {
        let deadline = min(end, .now + .seconds(3))
        let keyboardDeadline = min(deadline, .now + .milliseconds(950))
        var sampled = ContinuousClock.now
        guard var prior = read() else { return nil }
        var checkedTransition = false
        while visible && .now < deadline {
            // The alert checks and the capture itself may already take
            // longer than the sampling interval. Count that time too.
            // A local label search benefits from a head start. For a remote
            // view, wait for the latest pixels to avoid redundant scans.
            if point == nil && reading != .hints { beginReading(prior) }
            let earliest = sampled + .milliseconds(150)
            if .now < earliest { try await Task.sleep(until: earliest, clock: .continuous) }
            sampled = .now
            guard let next = read() else { return nil }
            if let change = prior.changes(from: next, around: point, through: finish), change.settled {
                // A newly displayed button may still be releasing its highlight.
                // Take one more sample on a small transition, then allow
                // continuously updating labels such as a stopwatch.
                // A search sheet may look stable before its keyboard appears.
                let waiting = expectingKeyboard && next.keyboardTop == nil && .now < keyboardDeadline
                if !waiting && (point != nil || change.total <= 22 || checkedTransition) {
                    guard clearForCapture() else { return nil }
                    if point == nil && (reading == .hints || prior.jpeg != next.jpeg) {
                        recognition?.cancel()
                        beginReading(next)
                    }
                    return next
                }
                checkedTransition = true
            }
            recognition?.cancel()
            recognition = nil
            prior = next
        }
        return nil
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
        var controls = target.tabBars.buttons.allElementsBoundByIndex
        if roaming {
            controls += target.descendants(matching: .any).matching(Self.editable).allElementsBoundByIndex
        }
        let candidates = controls.filter { control in
            let rect = control.frame
            return rect.contains(position(label, in: window)) && rect.contains(position(path.start, in: window)) &&
                control.isEnabled && control.isHittable
        }
        return candidates.count == 1 && clearForCapture()
    }

    private static let editable = NSPredicate(format: "elementType IN %@", [
        XCUIElement.ElementType.textField.rawValue, XCUIElement.ElementType.searchField.rawValue,
        XCUIElement.ElementType.textView.rawValue
    ])

    // Search sheets can move the field above the keyboard. Bind the next
    // input to its *new* visible location, only after an explicit tap. Some
    // iOS apps report no UI focus, even with the text keyboard on screen.
    private func editingAnchor(after tap: PilotPoint, frame: PilotFrame, appeared: Bool) -> FieldAnchor? {
        guard roaming, visible, let top = frame.keyboardTop else { return nil }
        let window = target.frame
        guard window.width > 0, window.height > 0 else { return nil }
        let region = CGRect(x: window.minX, y: window.minY, width: window.width,
                            height: min(top, 0.935) * window.height)
        let fields = target.descendants(matching: .any).matching(Self.editable).allElementsBoundByIndex
            .filter { region.intersects($0.frame) && $0.isEnabled && $0.isHittable }
        let focused = fields.filter { $0.hasFocus }
        let hit = position(tap, in: window)
        let direct = fields.filter { $0.frame.contains(hit) }
        let matches = !focused.isEmpty ? focused : (appeared && fields.count == 1 ? fields : direct)
        guard matches.count == 1, let field = matches.first, visible else { return nil }
        let rect = field.frame.intersection(region)
        guard !rect.isEmpty else { return nil }
        let point = PilotPoint(x: Int(((rect.midX - window.minX) / window.width * 1000).rounded()),
                               y: Int(((rect.midY - window.minY) / window.height * 1000).rounded()))
        return point.safe ? FieldAnchor(point: point, identifier: field.identifier, role: field.elementType) : nil
    }

    // No pasteboard or global typeText. The XCUI call itself
    // also requires that this particular element has keyboard focus.
    private func editingField(at anchor: FieldAnchor) -> XCUIElement? {
        guard roaming, clearForCapture(), target.keyboards.firstMatch.exists else { return nil }
        let hit = position(anchor.point, in: target.frame)
        let matches = target.descendants(matching: .any).matching(Self.editable).allElementsBoundByIndex
            .filter { $0.frame.contains(hit) && $0.isEnabled && $0.isHittable }
        guard matches.count == 1, let field = matches.first, visible,
              field.identifier == anchor.identifier, field.elementType == anchor.role else { return nil }
        return field
    }

    /// Foreground changes must be requested explicitly over the live wire.
    /// No observations are allowed until activation returns for this app.
    private func activate(_ id: String, isMuse: Bool = false) -> Bool {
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
        recognition = PilotRecognition(frame.jpeg, required: required)
    }

    private func labels() async -> [PilotWord]? {
        guard let scan = recognition else { return [] }
        defer { recognition = nil }
        return await scan.value()
    }

    func run() async throws {
        let monitor = Task { await monitorTarget() }
        defer {
            monitor.cancel()
            recognition?.cancel()
            pendingReview?.cancel()
            grant.stop()
            last = nil
        }
        while authorized {
            let packet = try await wire.next(until: end)
            guard authorized, !left, packet != .cancel else { return }
            if roaming {
                switch packet {
                case .showMuse:
                    guard !following, host.state == .runningForeground, let id = PilotTarget.museIdentifier,
                          activate(id, isMuse: true) else { await fail(.appUnavailable); return }
                    try wire.send(.museReady)
                    continue
                case .open(let key, let id):
                    guard following, visible, waitingInMuse == (last == nil),
                          grant.switchApp(key, to: id, now: now) else { await fail(.expired); return }
                    guard activate(id) else { await fail(.appUnavailable); return }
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

            var expectingKeyboard = false
            var changed: Bool?
            var verification: PilotReadback?
            var typed: (FieldAnchor, String?, String)?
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
                guard let before = try await settled(point, through: destination),
                      let diff = prior.changes(from: before, around: point, through: destination) else {
                    await fail(visible ? .unsafeScreen : .leftApp)
                    return
                }
                if !diff.settled {
                    // Never retry the previous coordinates. Return one fresh,
                    // stable observation for a completely new decision.
                    guard visible, let replacement = grant.replace(key, motion, now: now) else {
                        await fail(.changedScreen)
                        return
                    }
                    pendingReview?.cancel()
                    pendingReview = nil
                    field = nil
                    last = before
                    beginReading(before)
                    let words = await labels()
                    elements.removeAll()
                    lastWords = words ?? []
                    guard visible else { await fail(.leftApp); return }
                    guard !ScreenReview(target, image: before).protected, clearForCapture() else {
                        await fail(.unsafeScreen)
                        return
                    }
                    try wire.send(.refreshed(replacement, before.jpeg, nearInput: diff.nearInput, words: words))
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
                guard visible, !review.protected else { await fail(.unsafeScreen); return }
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
                    let scan = PilotRecognition(before.jpeg, required: false)
                    guard let words = await scan.value(), !words.isEmpty, visible,
                          !ActionReview.closeToSensitiveText(words, from: point, to: destination)
                    else { await fail(.ownerRequired); return }
                }
                let input: () -> Void
                if case .type(let text) = motion {
                    guard let anchor = field, let control = editingField(at: anchor) else {
                        await fail(.noField)
                        return
                    }
                    typed = (anchor, ScreenReview.value(of: control), text)
                    input = { control.typeText(text) }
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
                guard clearForCapture(), .now < end else { await fail(.unsafeScreen); return }
                // The host must still be able to approve this exact gesture.
                let cutoff = min(end, .now + .seconds(1.1))
                try wire.send(.prepared)
                guard try await wire.next(until: cutoff) == .commit else { return }
                let latestKeyboard = keyboard()
                guard latestKeyboard != .invalid, latestKeyboard.top == before.keyboardTop,
                      clearForCapture() else { await fail(.unsafeScreen); return }
                guard .now < cutoff, grant.spend(key, motion, now: now) else { return }
                if case .tap(let tap) = motion, roaming, before.keyboardTop == nil {
                    expectingKeyboard = expected?.role == .field ||
                        review.samples.contains { $0.role == .field && $0.center == tap }
                }
                input()
                field = nil
                // An XCTest call returning is distinct from a screen change.
                // Report it before capturing, in case the host expires here.
                try wire.send(.inputReturned)
                guard visible else { await fail(.leftApp); return }
            default: return
            }

            guard let result = try await settled(expectingKeyboard: expectingKeyboard),
                  let token = grant.observe(now: now) else {
                await fail(visible ? .unsafeScreen : .leftApp)
                return
            }
            if case .perform = packet, let last { changed = !last.matches(result) }
            if case .perform(_, .tap(let point), _) = packet {
                field = editingAnchor(after: point, frame: result, appeared: last?.keyboardTop == nil)
            } else if case .capture = packet, let anchor = field, result.keyboardTop != nil {
                // A read may retain a verified tap, but cannot create one.
                // Revalidate the same control and reject a different focus.
                let current = editingAnchor(after: anchor.point, frame: result, appeared: false)
                if current?.role != anchor.role || current?.identifier != anchor.identifier ||
                    editingField(at: anchor) == nil || current?.point != anchor.point {
                    field = nil
                }
            } else {
                field = nil
            }
            let review = ScreenReview(target, image: result)
            guard visible, !review.protected else { await fail(.unsafeScreen); return }
            elements = index.elements(review.samples, app: appScope)
            if let (anchor, before, text) = typed {
                verification = .unavailable
                if let field = editingField(at: anchor) {
                    verification = PilotReadback.compare(before: before, after: ScreenReview.value(of: field), input: text)
                }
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
            guard visible, clearForCapture() else { await fail(.leftApp); return }
            var details = PilotDetails(elements: elements, typed: verification,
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
