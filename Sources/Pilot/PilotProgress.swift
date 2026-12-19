import Foundation

/// The user authorized a finite, supervised time window. Its elapsed time
/// is measurable even while the owner is composing a request. Never invent
/// a number of steps or imply that an input has succeeded.
struct PilotProgress {
    enum Stage: Equatable {
        case connecting, waiting, opening, reading, sending, thinking, checking

        var title: String {
            switch self {
            case .connecting: String(localized: "Connecting to Muse")
            case .waiting: String(localized: "Waiting for a request")
            case .opening: String(localized: "Opening an app")
            case .reading: String(localized: "Checking the screen")
            case .sending: String(localized: "Sharing the screen")
            case .thinking: String(localized: "Waiting for Muse")
            case .checking: String(localized: "Checking the input")
            }
        }
    }

    struct Report: Equatable {
        let elapsed: Int64
        let remaining: Int64
        let stage: Stage
        let logSample: Bool

        var subtitle: String { String(localized: "\(stage.title) · Up to \(remaining)s left") }
    }

    let started: ContinuousClock.Instant
    private var last: Report?
    private var sample: Int64 = 0

    init(started: ContinuousClock.Instant) { self.started = started }

    mutating func report(_ stage: Stage, at now: ContinuousClock.Instant) -> Report? {
        let elapsed = started.duration(to: now).components.seconds
        let total = Int64(PilotGrant.lifetime)
        guard now >= started, elapsed < total else { return nil }
        if let last {
            guard elapsed >= last.elapsed,
                  elapsed > last.elapsed || stage != last.stage else { return nil }
        }
        let shouldLog = elapsed - sample >= 10
        if shouldLog { sample = elapsed }
        let report = Report(elapsed: elapsed, remaining: total - elapsed, stage: stage, logSample: shouldLog)
        last = report
        return report
    }
}
