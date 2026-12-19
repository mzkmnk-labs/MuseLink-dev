import Foundation

/// A display projection only. Neither input authorization nor the session
/// timer reads this clock. A later estimate cannot restore displayed time.
struct PilotProgress {
    typealias Instant = ContinuousClock.Instant
    let started: Instant
    private let startDate: Date
    private(set) var deadline: Instant
    private var status = SessionStatus.working

    init(started: Instant, startDate: Date? = nil) {
        self.started = started
        self.startDate = startDate ?? Date.now.addingTimeInterval(Instant.now.duration(to: started) / .seconds(1))
        deadline = started + .seconds(PilotGrant.lifetime)
    }

    mutating func update(_ phase: PilotRequestLifecycle.Phase, deadline limit: Instant, at now: Instant = .now) {
        guard status.active else { return }
        deadline = min(deadline, limit)
        switch phase {
        case .working, .returningToMuse: status = .working
        case .waiting: status = .waiting
        case .ended: status = now >= deadline ? .outOfTime : .ended
        }
    }

    func status(at now: Instant) -> SessionStatus {
        status.displayed(expired: now >= deadline)
    }

    /// Project once from the original start for system-rendered timers.
    var window: ClosedRange<Date> {
        let seconds = max(0, started.duration(to: deadline) / .seconds(1))
        return startDate...startDate.addingTimeInterval(seconds)
    }

    /// The system displays a static string between progress reports. Use the
    /// same projected deadline as the timer, even if a report arrives late.
    func systemSubtitle(for status: SessionStatus, locale: Locale = .autoupdatingCurrent,
                        timeZone: TimeZone = .autoupdatingCurrent, bundle: Bundle = .main) -> String {
        guard status.active else { return String(localized: "Session ended", bundle: bundle) }
        let style = Date.FormatStyle(date: .omitted, time: .standard, locale: locale, timeZone: timeZone)
        let time = window.upperBound.formatted(style)
        return String(localized: "Ends by \(time)", bundle: bundle)
    }

    struct Report: Equatable {
        let elapsed: Int64
        let remaining: Int64
        let status: SessionStatus
        let logSample: Bool
    }

    /// Throttle system updates independently of the app and Live Activity.
    struct Reporter {
        private var last: Report?
        private var sample: Int64 = 0

        mutating func report(_ progress: PilotProgress, at now: Instant) -> Report? {
            guard now >= progress.started else { return nil }
            let elapsed = progress.started.duration(to: now).components.seconds
            let status = progress.status(at: now)
            let remaining = status.active ? now.duration(to: progress.deadline).components.seconds : 0
            if let last {
                guard last.status.active, elapsed >= last.elapsed,
                      elapsed > last.elapsed || status != last.status || remaining < last.remaining else { return nil }
            }
            let shouldLog = elapsed - sample >= 10
            if shouldLog { sample = elapsed }
            let report = Report(elapsed: elapsed, remaining: remaining, status: status, logSample: shouldLog)
            last = report
            return report
        }
    }
}
