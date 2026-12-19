import Foundation

extension PilotTests {
    static func requestLifecycle() {
        typealias Lifecycle = PilotRequestLifecycle
        let start = ContinuousClock.now
        let screen = Lifecycle.Context(frame: frame, elementNumbers: [1, 2], editorBound: true, pendingPath: true)
        let next = Lifecycle.Context(frame: "0123456789ab", elementNumbers: [1], editorBound: false, pendingPath: false)
        var state = Lifecycle(sessionStarted: start)
        let first = state.request
        expectEqual(state.phase, .working)
        expect(!state.apply(.returnToMuse(first), at: start))
        expect(!state.apply(.returnedToMuse(first), at: start))
        expect(state.apply(.beginOperation(first, frame: nil), at: start))
        guard let read = state.pending else { expect(false); return }
        expect(!state.apply(.returnToMuse(first), at: start))
        expect(state.apply(.result(read, .unverified(screen)), at: start))
        expect(!state.apply(.returnToMuse(first), at: start))
        expect(!state.apply(.result(read, .verified(screen)), at: start))

        expect(state.apply(.beginOperation(first, frame: frame), at: start))
        guard let check = state.pending else { expect(false); return }
        expect(!state.apply(.result(read, .verified(screen)), at: start))
        expectEqual(state.pending, check)
        expect(state.apply(.result(check, .verified(screen)), at: start))
        expectEqual(state.context, screen)

        // Starting more work invalidates even a previously verified result.
        var busy = state
        expect(busy.apply(.beginOperation(first, frame: frame), at: start))
        guard let input = busy.pending else { expect(false); return }
        expect(!busy.apply(.beginOperation(first, frame: nil), at: start))
        expect(!busy.apply(.returnToMuse(first), at: start))
        expect(busy.apply(.result(input, .unknownInput), at: start))
        expectEqual(busy.phase, .ended)
        expectEqual(busy.context, nil)
        expectEqual(busy.pending, nil)
        expect(!busy.apply(.result(input, .verified(next)), at: start))
        expect(!busy.apply(.beginOperation(first, frame: nil), at: start))

        let returning = start + .seconds(5)
        expect(state.apply(.returnToMuse(first), at: returning))
        expectEqual(state.phase, .returningToMuse)
        let date = Date(timeIntervalSince1970: 1000)
        var display = PilotProgress(started: start, startDate: date)
        display.update(state.phase, deadline: state.deadline)
        expectEqual(display.status(at: returning), .working)
        expectEqual(state.context, nil)
        expect(!state.apply(.result(check, .verified(screen)), at: returning))
        expect(!state.apply(.beginOperation(first, frame: nil), at: returning))
        expect(!state.apply(.beginRequest(first), at: returning))
        for event in [Lifecycle.Event.stop, .lostForeground, .disconnect, .finish(first)] {
            var cancelled = state
            expect(cancelled.apply(event, at: returning))
            expect(!cancelled.apply(.returnedToMuse(first), at: returning))
            expect(!cancelled.apply(.beginRequest(first), at: returning))
            expectEqual(cancelled.phase, .ended)
        }

        var expired = state
        expect(!expired.apply(.returnedToMuse(first), at: returning, backgroundDeadline: returning))
        expectEqual(expired.phase, .ended)
        expect(state.apply(.returnedToMuse(first), at: returning))
        let second = state.request
        expect(first != second)
        expectEqual(state.phase, .waiting)
        expect(!state.apply(.beginRequest(first), at: returning))
        expect(!state.apply(.beginOperation(second, frame: nil), at: returning))
        expect(!state.apply(.returnedToMuse(first), at: returning))

        for event in [Lifecycle.Event.stop, .lostForeground, .disconnect] {
            var interrupted = state
            expect(interrupted.apply(event, at: returning))
            var ended = display
            ended.update(interrupted.phase, deadline: interrupted.deadline, at: returning)
            expectEqual(ended.status(at: returning), .ended)
            expectEqual(ended.status(at: interrupted.deadline), .ended)
            expect(!interrupted.apply(.beginRequest(second), at: returning))
        }

        let cutoff = start + .seconds(26)
        var short = state
        expect(short.apply(.tick, at: returning, backgroundDeadline: cutoff))
        // Fixture only. No new request or return path in the host.
        var exhausted = display
        exhausted.update(.waiting, deadline: returning)
        expectEqual(exhausted.status(at: returning), .outOfTime)
        exhausted.update(.working, deadline: state.deadline)
        expectEqual(exhausted.status(at: returning), .outOfTime)
        var reports = PilotProgress.Reporter()
        display.update(short.phase, deadline: short.deadline)
        let waiting = reports.report(display, at: returning)
        expectEqual(waiting?.status, .waiting)
        expectEqual(waiting?.remaining, 21)
        expectEqual(display.window, date...date.addingTimeInterval(26))
        display.update(.working, deadline: state.deadline)
        expectEqual(display.deadline, cutoff)
        display.update(short.phase, deadline: state.deadline)
        expectEqual(display.window.upperBound, date.addingTimeInterval(26))
        expectEqual(display.status(at: cutoff - .milliseconds(1)), .waiting)
        expectEqual(display.status(at: cutoff), .outOfTime)
        expectEqual(reports.report(display, at: cutoff)?.remaining, 0)
        expectEqual(SessionStatus.waiting.displayed(expired: true), .outOfTime)
        expectEqual(SessionStatus.ended.displayed(expired: true), .ended)
        expect(!SessionStatus.outOfTime.active && SessionStatus.waiting.active)
        expect(short.apply(.tick, at: cutoff - .milliseconds(1), backgroundDeadline: state.deadline))
        expectEqual(short.phase, .waiting)
        expectEqual(short.deadline, cutoff)
        expect(!short.apply(.beginRequest(second), at: cutoff))
        expect(!short.apply(.beginRequest(second), at: cutoff + .seconds(1)))
        expectEqual(short.phase, .ended)
        display.update(short.phase, deadline: short.deadline, at: cutoff)
        expectEqual(display.status(at: cutoff), .outOfTime)

        let deadline = start + .seconds(PilotGrant.lifetime)
        let late = deadline - .seconds(1)
        expect(state.apply(.beginRequest(second), at: late))
        expectEqual(state.phase, .working)
        expectEqual(state.context, nil)
        expectEqual(state.deadline, deadline)
        expect(!state.apply(.returnToMuse(second), at: late))
        expect(!state.apply(.beginOperation(first, frame: nil), at: late))
        expect(!state.apply(.beginOperation(second, frame: frame), at: late))
        expect(!state.apply(.finish(first), at: late))
        expect(state.apply(.beginOperation(second, frame: nil), at: late))
        guard let current = state.pending else { expect(false); return }
        expect(!state.apply(.result(check, .verified(screen)), at: late))
        expect(!state.apply(.result(check, .unknownInput), at: late))
        expectEqual(state.pending, current)
        expectEqual(state.context, nil)
        var stopped = state
        expect(stopped.apply(.stop, at: late))
        expectEqual(stopped.pending, nil)
        expect(!stopped.apply(.result(current, .verified(next)), at: late))
        expectEqual(stopped.phase, .ended)
        expect(state.apply(.result(current, .verified(next)), at: late))
        expectEqual(state.context, next)
        expect(!state.apply(.returnToMuse(first), at: late))
        expect(!state.apply(.returnToMuse(second), at: deadline))
        expectEqual(state.phase, .ended)
        expectEqual(state.context, nil)
    }

    @MainActor static func progressStops() {
        var stopped = 0
        var current = ActivityStop(id: "new") { stopped += 1 }
        current.take("old")?()
        expectEqual(stopped, 0)
        current.take("new")?()
        current.take("new")?()
        expectEqual(stopped, 1)

        // The standalone tests link the real no-widget implementation.
        let start = ContinuousClock.now
        expectEqual(PilotPacket.leftApp.stopWhileWatching(exchanging: false), .pilotFocusLost)
        expectEqual(PilotPacket.leftApp.stopWhileWatching(exchanging: true), .pilotFocusLost)
        expectEqual(PilotPacket.prepared.stopWhileWatching(exchanging: true), nil)
        expectEqual(PilotPacket.prepared.stopWhileWatching(exchanging: false), .pilotLost)
        for event in [PilotRequestLifecycle.Event.stop, .lostForeground] {
            var session = PilotRequestLifecycle(sessionStarted: start)
            var display = PilotProgress(started: start)
            let live = PilotLiveProgress()
            live.begin(display) { stopped += 1 }
            live.update(display)
            live.handoff()
            expect(session.apply(event, at: start))
            display.update(session.phase, deadline: session.deadline)
            expectEqual(display.status(at: start), .ended)
            expect(!session.apply(.beginOperation(session.request, frame: nil), at: start))
            expect(live.finish() == nil)
            expectEqual(stopped, 1)
        }
    }
}
