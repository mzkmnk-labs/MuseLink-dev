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
    private var backgroundLimit: Date?
    private var id: String?
    private var onStop: (() -> Void)?
    private var updates: AsyncStream<State>.Continuation?
    private var writer: Task<Void, Never>?

    func begin(started: ContinuousClock.Instant, deadline: ContinuousClock.Instant,
               stop: @escaping () -> Void) {
        guard !began else { return }
        began = true
        let now = ContinuousClock.now
        guard started <= now, now < deadline, Self.current == nil,
              UIApplication.shared.applicationState == .active,
              ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        // This wall-clock projection is only for system-rendered timers.
        let date = Date.now
        let first = date.addingTimeInterval(now.duration(to: started) / .seconds(1))
        let last = date.addingTimeInterval(now.duration(to: deadline) / .seconds(1))
        let initial = State(phase: .connecting, checks: 0)
        guard let display = try? Display.request(
            attributes: SessionActivity(window: first...last),
            content: ActivityContent(state: initial, staleDate: last), pushType: nil
        ) else { return }

        id = display.id
        onStop = stop
        Self.current = self
        // A single writer preserves order, coalesces bursts, and always
        // dismisses after the final update. No periodic wakeups or pushes.
        let (stream, continuation) = AsyncStream<State>.makeStream(bufferingPolicy: .bufferingNewest(1))
        updates = continuation
        writer = Task.detached {
            var previous = initial
            for await state in stream {
                guard state != previous, ContinuousClock.now < deadline else { continue }
                let expiry = min(last, state.backgroundLimit ?? last)
                await display.update(ActivityContent(state: state, staleDate: expiry))
                previous = state
            }
            await display.dismiss()
        }
    }

    func update(_ stage: PilotProgress.Stage, checks: Int, remaining: TimeInterval? = nil) {
        guard let updates else { return }
        let phase: SessionActivity.Phase = switch stage {
        case .connecting: .connecting
        case .waiting: .waiting
        case .opening: .opening
        case .reading: .reading
        case .sending: .sending
        case .thinking: .thinking
        case .checking: .checking
        }
        // Project the smaller UIKit allowance into the display timer.
        // The monotonic input clock remains the source of authority.
        if let remaining, remaining.isFinite, remaining > 0 {
            let limit = Date.now.addingTimeInterval(remaining)
            if backgroundLimit.map({ $0.timeIntervalSince(limit) > 0.25 }) ?? true {
                backgroundLimit = limit
            }
        } else if remaining == nil {
            backgroundLimit = nil
        }
        updates.yield(State(phase: phase, checks: checks, backgroundLimit: backgroundLimit))
    }

    /// iOS supplies its own cancellable Live Activity for continued work.
    /// Honor a Stop tap already in flight during that transition.
    func handoff() {
        updates?.finish()
        updates = nil
    }

    @discardableResult func finish() -> Task<Void, Never>? {
        began = true
        if Self.current === self { Self.current = nil }
        onStop = nil
        handoff()
        return writer
    }

    deinit { updates?.finish() }

    static func stop(activityID: String) async {
        if let current, current.id == activityID, let stop = current.onStop {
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
        for display in Display.activities where display.id != current?.id {
            Task { [id = display.id] in await Display.dismiss(id) }
        }
    }
}

private extension Activity where Attributes == SessionActivity {
    static func dismiss(_ id: String) async {
        await activities.first { $0.id == id }?.dismiss()
    }

    func dismiss() async {
        let state = SessionActivity.ContentState(phase: .ended, checks: content.state.checks)
        await end(ActivityContent(state: state, staleDate: nil), dismissalPolicy: .immediate)
    }
}
#else
import Foundation

@MainActor final class PilotLiveProgress {
    func begin(started: ContinuousClock.Instant, deadline: ContinuousClock.Instant,
               stop: @escaping () -> Void) {}
    func update(_ stage: PilotProgress.Stage, checks: Int, remaining: TimeInterval? = nil) {}
    func handoff() {}
    @discardableResult func finish() -> Task<Void, Never>? { nil }
    static func cleanup() {}
}
#endif
