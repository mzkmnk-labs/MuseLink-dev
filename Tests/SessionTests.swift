import Foundation
import Testing
@testable import MuseLink

struct SessionTests {
    @Test func lostAssertionDuringHitTestPreventsCommit() async throws {
        let lab = try Harness()
        try await lab.start(DevicePeer.apps)
        let first = try await lab.frame(.launch(DevicePeer.calculator, nil))
        lab.peer.state.withLock { $0.dropOnValidation = true }
        await #expect(throws: Failure.disconnected) { try await lab.perform(.tap(first.id, 2)) }
        #expect(lab.peer.state.withLock { $0.reportCount } == 0)
        let fresh = try await lab.frame()
        #expect(fresh.observation.generation != first.observation.generation)
        await #expect(throws: Failure.stale) { try await lab.perform(.tap(first.id, 2)) }
        await lab.supervisor.stop()
    }

    @Test func monitorRecoversWithNoClientRequests() async throws {
        let lab = try Harness()
        try await lab.start(DevicePeer.apps)
        let grant = try await lab.perform(.status).session
        let before = try await lab.frame(.launch(DevicePeer.calculator, nil))
        lab.peer.state.withLock { $0.route = .offline }
        try await waitUntil { lab.peer.state.withLock { $0.offlineChecks > 0 } }
        lab.peer.state.withLock { $0.route = .wifi }
        try await waitUntil { lab.peer.state.withLock { $0.sessions == 2 } }
        // No MCP traffic was needed for either detection or recovery.
        await #expect(throws: Failure.stale) { try await lab.perform(.tap(before.id, 2)) }
        let recovered = try await lab.perform(.screen)
        #expect(recovered.session == grant)
        #expect(lab.peer.state.withLock { $0.launches } == 1)
        #expect(lab.peer.state.withLock { $0.reportCount } == 0)
        await lab.supervisor.stop()
    }

    @Test func deadChannelOnSameRouteInvalidatesOnlyOldFrames() async throws {
        let lab = try Harness()
        try await lab.start(DevicePeer.apps)
        let first = try await lab.frame(.launch(DevicePeer.calculator, nil))
        lab.peer.state.withLock { $0.channelEpoch += 1 }
        await #expect(throws: Failure.stale) { try await lab.perform(.tap(first.id, 2)) }
        #expect(lab.peer.state.withLock { $0.reportCount } == 0)
        let replacement = try await lab.frame()
        let status = try await lab.perform(.status)
        #expect(status.status?.generation == 2)
        _ = try await lab.perform(.tap(replacement.id, 2))
        #expect(lab.peer.state.withLock { $0.inputCount } == 1)
        await lab.supervisor.stop()
    }

    @Test func deadlineCannotBeExtendedByWaiting() async throws {
        let lab = try Harness()
        try await lab.start(DevicePeer.apps, seconds: 10)
        let old = try await lab.frame(.launch(DevicePeer.calculator, nil))
        await #expect(throws: Failure.expired) { try await lab.perform(.wait(10_000)) }
        await #expect(throws: Failure.sessionRequired) { try await lab.perform(.tap(old.id, 2)) }
        #expect(lab.peer.state.withLock { $0.reportCount } == 0)
    }

    private func waitUntil(_ ready: () -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(9)
        while !ready() {
            guard ContinuousClock.now < limit else { throw Failure.timeout }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    @Test func unapprovedActionsStopBeforeHID() async throws {
        let lab = try Harness()
        var frame = try await lab.launchLab([lab.control("送信"), lab.control("Delete", y: 480, id: 3),
                                             lab.control("支払う", y: 630, id: 4)])
        let cases: [(Risk, (String) -> Command)] = [
            (.send, { .tap($0, 1) }),
            (.deletion, { .point($0, Point(x: 80, y: 500)) }),
            (.payment, { .tap($0, 3) }),
            (.send, { .swipe($0, Point(x: 90, y: 260), Point(x: 90, y: 440), 110) }),
            (.unknown, { .point($0, Point(x: 290, y: 480)) }),
            (.unknown, { .swipe($0, Point(x: 150, y: 600), Point(x: 300, y: 600), 150) }),
        ]
        for (reason, make) in cases {
            let action = make(frame.id)
            await #expect(throws: Failure.denied) { try await lab.perform(action) }
            #expect(lab.owner.state.withLock { $0.risks.last } == reason)
            await #expect(throws: Failure.stale) { try await lab.perform(action) }
            frame = try await lab.frame()
        }
        #expect(lab.owner.state.withLock { $0.risks.count } == cases.count)
        #expect(lab.peer.state.withLock { $0.reportCount } == 0)
        await lab.supervisor.stop()
    }

    @Test func approvalsAreOneShotAndScreenBound() async throws {
        let lab = try Harness()
        let first = try await lab.launchLab([lab.control("Send")])
        lab.owner.state.withLock {
            $0.next = .allowOnce
            $0.onPrompt = { [peer = lab.peer] in peer.state.withLock { $0.extra[0].label = "Delete" } }
        }
        await #expect(throws: Failure.stale) { try await lab.perform(.tap(first.id, 1)) }
        #expect(lab.peer.state.withLock { $0.reportCount } == 0)
        let fresh = try await lab.frame()
        lab.owner.state.withLock { $0.next = .allowOnce }
        let after = try await lab.frame(.tap(fresh.id, 1))
        await #expect(throws: Failure.denied) { try await lab.perform(.tap(after.id, 1)) }
        #expect(lab.peer.state.withLock { $0.inputCount } == 1)
        #expect(lab.owner.state.withLock { $0.risks } == [.send, .deletion, .deletion])
        await lab.supervisor.stop()
    }

    @Test func concurrentStopCancelsApproval() async throws {
        let lab = try Harness()
        let frame = try await lab.launchLab([lab.control("Delete")])
        lab.owner.state.withLock { $0.next = .wait }
        let pending = Task { try await lab.perform(.tap(frame.id, 1)) }
        try await lab.owner.waitForPrompt()
        await #expect(throws: Failure.busy) { try await lab.perform(.screen) }
        await lab.supervisor.stop()
        await #expect(throws: Failure.cancelled) { try await pending.value }
        #expect(lab.peer.state.withLock { $0.reportCount } == 0)
        await #expect(throws: Failure.sessionRequired) { try await lab.perform(.screen) }
    }

    @Test func noUnattendedControl() async throws {
        let lab = try Harness()
        await #expect(throws: Failure.sessionRequired) { try await lab.perform(.status) }
        await #expect(throws: Failure.invalidArguments) { try await lab.start([]) }
        await #expect(throws: Failure.invalidArguments) { try await lab.start(["com.apple.springboard"]) }
        await #expect(throws: Failure.invalidArguments) { try await lab.start(seconds: 1801) }
        await #expect(throws: Failure.invalidArguments) { try await lab.start(seconds: 9) }
        try await lab.start()
        await #expect(throws: Failure.busy) { try await lab.start() }
        await #expect(throws: Failure.launchRequired) { try await lab.perform(.screen) }
        await #expect(throws: Failure.appNotAllowed) { try await lab.perform(.launch(DevicePeer.clock, nil)) }
        let other = try lab.vault.authenticate(lab.vault.issue("second"))
        await #expect(throws: Failure.unauthorized) {
            try await lab.supervisor.perform(.launch(DevicePeer.lab, nil), credential: other, client: Lifetime())
        }
        #expect(lab.peer.state.withLock { $0.launches } == 0)
        let launch = try await lab.frame(.launch(DevicePeer.lab, nil))
        await #expect(throws: Failure.stale) { try await lab.perform(.launch(DevicePeer.lab, nil)) }
        await #expect(throws: Failure.mask) { try await lab.perform(.point(launch.id, Point(x: 120, y: 15))) }
        await #expect(throws: Failure.stale) { try await lab.perform(.tap(launch.id, 1)) }
        let updated = try await lab.frame(.wait(10))
        #expect(updated.id != launch.id)
        let cancelled = Lifetime()
        cancelled.end()
        await #expect(throws: Failure.cancelled) {
            try await lab.perform(.launch(DevicePeer.lab, updated.id), client: cancelled)
        }
        #expect(lab.peer.state.withLock { $0.launches } == 1)
        await lab.supervisor.stop()
    }

    @Test func disconnectKeepsGrantButDropsFrame() async throws {
        let lab = try Harness()
        try await lab.start(DevicePeer.apps)
        let grant = try await lab.perform(.status).session
        let old = try await lab.frame(.launch(DevicePeer.calculator, nil))
        lab.peer.state.withLock { $0.route = .offline }
        let offline = try await lab.perform(.status)
        #expect(offline.status?.issue == .disconnected)
        #expect(offline.session == grant)
        lab.peer.state.withLock { $0.route = .wifi }
        let recovered = try await lab.perform(.status)
        #expect(recovered.status?.route == .wifi)
        #expect(recovered.status?.generation == 2)
        #expect(recovered.session == grant)
        await #expect(throws: Failure.stale) { try await lab.perform(.tap(old.id, 1)) }
        let fresh = try await lab.frame()
        _ = try await lab.perform(.tap(fresh.id, 2))
        #expect(lab.peer.state.withLock { $0.inputCount } == 1)
        #expect(lab.peer.state.withLock { $0.launches } == 1)
        #expect(lab.owner.state.withLock { $0.starts } == 1)
        await lab.supervisor.stop()
    }

    @Test func lockedPhoneStopsWithoutUnlocking() async throws {
        let lab = try Harness()
        try await lab.start(DevicePeer.apps)
        let frame = try await lab.frame(.launch(DevicePeer.calculator, nil))
        lab.peer.state.withLock { $0.locked = true }
        await #expect(throws: Failure.locked) { try await lab.perform(.tap(frame.id, 2)) }
        #expect(lab.peer.state.withLock { $0.locked })
        lab.peer.state.withLock { $0.locked = false }
        await #expect(throws: Failure.sessionRequired) { try await lab.perform(.screen) }
        #expect(lab.peer.state.withLock { $0.reportCount } == 0)
    }

    @Test func changedForegroundAndProtectedSurfaceEndGrant() async throws {
        let lab = try Harness()
        let old = try await lab.launchLab([lab.control("Test")])
        lab.peer.state.withLock { $0.app = DevicePeer.maps }
        await #expect(throws: Failure.foreground) { try await lab.perform(.screen) }
        await #expect(throws: Failure.sessionRequired) { try await lab.perform(.tap(old.id, 1)) }
        _ = try await lab.launchLab([lab.control("Test")])
        lab.peer.state.withLock { $0.extra[0].role = "UISecureTextField" }
        await #expect(throws: Failure.protectedScreen) { try await lab.perform(.screen) }
        await #expect(throws: Failure.sessionRequired) { try await lab.perform(.status) }
        #expect(lab.peer.state.withLock { $0.reportCount } == 0)
    }

    @Test func unknownOutcomeEndsGrantWithoutReplay() async throws {
        let lab = try Harness()
        try await lab.start(DevicePeer.apps)
        let frame = try await lab.frame(.launch(DevicePeer.calculator, nil))
        lab.peer.state.withLock { $0.failNextBarrier = true }
        let input = Command.tap(frame.id, 2)
        await #expect(throws: Failure.outcomeUnknown) { try await lab.perform(input) }
        await #expect(throws: Failure.sessionRequired) { try await lab.perform(input) }
        #expect(lab.peer.state.withLock { $0.inputCount } == 1)
        #expect(lab.peer.state.withLock { $0.reportCount } == 2)
    }

    @Test func focusLossBetweenChordsPreventsPaste() async throws {
        let lab = try Harness()
        try await lab.start(DevicePeer.apps)
        let frame = try await lab.frame(.launch(DevicePeer.maps, nil))
        let field = try await lab.frame(.tap(frame.id, 1))
        lab.peer.state.withLock { $0.loseFocusOnSelection = true }
        await #expect(throws: Failure.outcomeUnknown) { try await lab.perform(.type(field.id, "test")) }
        #expect(lab.peer.state.withLock { $0.field.isEmpty })
        #expect(lab.peer.state.withLock { $0.inputCount } == 1)
        await #expect(throws: Failure.sessionRequired) { try await lab.perform(.screen) }
    }

    @Test func verifiedReadbackAndPrivateAudit() async throws {
        let lab = try Harness()
        try await lab.start(DevicePeer.apps)
        let frame = try await lab.frame(.launch(DevicePeer.maps, nil))
        let text = String(UUID().uuidString.prefix(16))
        await #expect(throws: Failure.noFocus) { try await lab.perform(.type(frame.id, text)) }
        let next = try await lab.frame()
        let field = try await lab.frame(.tap(next.id, 1))
        let outcome = try await lab.perform(.type(field.id, text))
        #expect(outcome.verification == .matched)
        let after = try #require(outcome.screen?.id)
        lab.peer.state.withLock { $0.ignorePaste = true }
        let wrong = try await lab.perform(.type(after, "other"))
        #expect(wrong.verification == .different)
        #expect(try wrong.toolResult()["isError"].bool == true)
        #expect(lab.peer.state.withLock { $0.inputCount } == 3)
        await lab.supervisor.stop()
        let record = try Home.read(lab.home.path("audit.ndjson"))
        let mismatchLogged = record.range(of: Data("different".utf8)) != nil
        #expect(mismatchLogged)
        let hidden = [text, lab.name, lab.token, lab.peer.id.uuidString, DevicePeer.maps, "検索", "other",
                      "jpeg", "image", field.id, field.observation.image.base64EncodedString()]
        for value in hidden {
            let absent = record.range(of: Data(value.utf8)) == nil
            #expect(absent)
        }
        for item in record.split(separator: 10) {
            let fields = try #require(JSON.parse(Data(item)).object)
            #expect(Set(fields.keys).isSubset(of: ["time", "event", "result", "error"]))
        }
    }

    @Test func approvedSwipeUsesOnePath() async throws {
        let lab = try Harness()
        let frame = try await lab.launchLab([])
        lab.owner.state.withLock { $0.next = .allowOnce }
        _ = try await lab.perform(.swipe(frame.id, .init(x: 85, y: 350), .init(x: 85, y: 560), 150))
        #expect(lab.peer.state.withLock { $0.swipes } == 1)
        #expect(lab.peer.state.withLock { $0.inputCount } == 0)
        #expect(lab.peer.state.withLock { $0.reportCount } > 3)
        await lab.supervisor.stop()
    }
}
