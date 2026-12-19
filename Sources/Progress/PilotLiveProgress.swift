import Foundation

#if MUSELINK_ACTIVITY
import ActivityKit
import UIKit

/// A display for a single foreground-authorized session. Nothing here can
/// start a session, acquire more background time, or extend its deadline.
@MainActor final class PilotLiveProgress {
    private typealias Display = Activity<SessionActivity>
    private typealias State = SessionActivity.ContentState
    private static weak var current: PilotLiveProgress?

    private var began = false
    private var owner: ActivityStop?
    private var updates: AsyncStream<State>.Continuation?
    private var writer: Task<Void, Never>?

    func begin(_ progress: PilotProgress, stop: @escaping () -> Void) {
        guard !began else { return }
        began = true
        let now = ContinuousClock.now
        guard progress.started <= now, now < progress.deadline, Self.current == nil,
              UIApplication.shared.applicationState == .active,
              ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        let initial = State(phase: progress.status(at: now), deadline: progress.window.upperBound)
        guard let display = try? Display.request(
            attributes: SessionActivity(window: progress.window),
            content: ActivityContent(state: initial, staleDate: initial.deadline), pushType: nil
        ) else { return }

        owner = ActivityStop(id: display.id, action: stop)
        Self.current = self
        // A single writer preserves order and coalesces bursts.
        let (stream, continuation) = AsyncStream<State>.makeStream(bufferingPolicy: .bufferingNewest(1))
        updates = continuation
        writer = Task.detached {
            var previous = initial
            for await state in stream {
                guard state != previous else { continue }
                await display.update(ActivityContent(state: state, staleDate: state.deadline))
                previous = state
            }
            await display.dismiss(expired: previous.phase == .outOfTime)
        }
    }

    func update(_ progress: PilotProgress) {
        updates?.yield(State(phase: progress.status(at: .now), deadline: progress.window.upperBound))
    }

    /// iOS supplies its own cancellable Live Activity for continued work.
    func handoff() {
        updates?.finish()
        updates = nil
    }

    @discardableResult func finish(expired: Bool = false) -> Task<Void, Never>? {
        began = true
        if Self.current === self { Self.current = nil }
        owner = nil
        if expired { updates?.yield(State(phase: .outOfTime, deadline: .now)) }
        handoff()
        return writer
    }

    deinit { updates?.finish() }

    static func stop(activityID: String) async {
        if let current, let stop = current.owner?.take(activityID) {
            current.finish()
            stop()
            await current.writer?.value
        } else {
            // A cold launch or delayed tap can remove its own stale display
            // but can never adopt or stop another session.
            await Display.dismiss(activityID)
        }
    }

    static func cleanup() {
        // Snapshot synchronously so a newly started session can't be swept up.
        for display in Display.activities where display.id != current?.owner?.id {
            Task { [id = display.id] in await Display.dismiss(id) }
        }
    }
}

private extension Activity where Attributes == SessionActivity {
    static func dismiss(_ id: String) async {
        await activities.first { $0.id == id }?.dismiss()
    }

    func dismiss(expired: Bool = false) async {
        let state = SessionActivity.ContentState(phase: expired ? .outOfTime : .ended, deadline: .now)
        await end(ActivityContent(state: state, staleDate: nil),
                  dismissalPolicy: expired ? .after(Date.now.addingTimeInterval(5)) : .immediate)
    }
}
#else
@MainActor final class PilotLiveProgress {
    func begin(_ progress: PilotProgress, stop: @escaping () -> Void) {}
    func update(_ progress: PilotProgress) {}
    func handoff() {}
    @discardableResult func finish(expired: Bool = false) -> Task<Void, Never>? { nil }
    static func cleanup() {}
}
#endif
