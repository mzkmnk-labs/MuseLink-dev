import BackgroundTasks
import UIKit

/// One already-authorized session. Scheduling can only extend the time
/// available for Vision and the Muse exchange. It cannot start a runner,
/// pick an app, request a screenshot, or revive an ended session.
@MainActor final class PilotWork {
    private var processing: BGContinuedProcessingTask?
    private var lease = UIBackgroundTaskIdentifier.invalid
    private var usingGrace = false
    private var backgroundSince: ContinuousClock.Instant?
    private var priorBackground = Duration.zero
    private var generation = 0
    private var ended = false
    private var submitted = false
    private var submission: Task<Void, Never>?
    private let identifier = (Bundle.main.bundleIdentifier ?? "") + ".pilot." + UUID().uuidString
    private var event: ((Mark) -> Void)?
    private var progress: PilotProgress?
    private var reporter = PilotProgress.Reporter()
    private var reporting: Task<Void, Never>?

    var running: Bool {
        guard !ended else { return false }
        if let processing { return !processing.progress.isCancelled }
        return lease != .invalid
    }

    // Only consult UIKit's estimate for a foreground-acquired assertion,
    // once in the background. A continued task has its own expiry handler.
    func enteredBackground() {
        if !ended && backgroundSince == nil { backgroundSince = .now }
    }

    func timeLeft(before deadline: ContinuousClock.Instant) -> TimeInterval {
        guard running else { return 0 }
        let session = ContinuousClock.now.duration(to: deadline) / .seconds(1)
        if processing != nil { return max(0, session) }
        guard let backgroundSince, UIApplication.shared.applicationState == .background else { return 0 }
        let spent = priorBackground + backgroundSince.duration(to: .now)
        return PilotBudget.remaining(session: session, graceSpent: spent / .seconds(1),
                                     estimate: UIApplication.shared.backgroundTimeRemaining)
    }

    func canConfirm(before deadline: ContinuousClock.Instant) -> Bool {
        PilotBudget.canBegin(timeLeft(before: deadline))
    }

    func begin(_ progress: PilotProgress,
               event: @escaping (Mark) -> Void) {
        guard !submitted, !ended else { return }
        self.event = event
        self.progress = progress
        submitted = true
        let scheduler = BGTaskScheduler.shared
        let registered = scheduler.register(forTaskWithIdentifier: identifier, using: .main) { [weak self] raw in
            MainActor.assumeIsolated {
                guard let self, !self.ended, let task = raw as? BGContinuedProcessingTask else {
                    raw.setTaskCompleted(success: false)
                    return
                }
                self.processing = task
                task.expirationHandler = { [weak self] in
                    Task { @MainActor in
                        guard let self, !self.ended else { return }
                        if self.processing?.progress.isCancelled == true { self.event?(.pilotStopped) }
                        else { self.event?(.pilotProcessingExpired) }
                    }
                }
                task.progress.cancellationHandler = { [weak self] in
                    Task { @MainActor in self?.event?(.pilotStopped) }
                }
                self.releaseGrace()
                task.progress.totalUnitCount = Int64(PilotGrant.lifetime)
                self.event?(.pilotProcessing)
                self.publish()
                // One reporting loop per granted task. This never extends
                // the original deadline, starts a lease, or sends traffic.
                self.reporting = Task { [weak self] in
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .seconds(5)) } catch { return }
                        guard let self, !self.ended, self.processing != nil else { return }
                        self.publish()
                    }
                }
            }
        }
        guard registered else { event(.pilotDeclined); return }
        let status = progress.status(at: .now)
        let subtitle = progress.systemSubtitle(for: status)
        submission = Task.detached { [weak self, identifier] in
            guard !Task.isCancelled else { return }
            let request = BGContinuedProcessingTaskRequest(identifier: identifier,
                                                          title: status.title, subtitle: subtitle)
            // Never queue work that might begin after the user's request.
            request.strategy = .fail
            do { try await BGTaskScheduler.shared.submitTaskRequest(request) }
            catch { await self?.declined() }
        }
    }

    private func declined() { event?(.pilotDeclined) }

    func update(_ progress: PilotProgress) {
        self.progress = progress
        publish()
    }

    private func publish() {
        guard !ended, let processing, !processing.progress.isCancelled,
              let progress, let update = reporter.report(progress, at: .now) else { return }
        if update.status.active {
            processing.progress.totalUnitCount = max(1, progress.started.duration(to: progress.deadline).components.seconds)
            processing.progress.completedUnitCount = min(update.elapsed, processing.progress.totalUnitCount - 1)
        }
        processing.updateTitle(update.status.title, subtitle: progress.systemSubtitle(for: update.status))
        if update.logSample { event?(.pilotTimeReported) }
    }

    /// Fallback when iOS declines continued processing or hasn't called the
    /// handler yet. Never renew a lease while the target is in front.
    func prepareGrace() {
        guard !ended, processing == nil, !running, UIApplication.shared.applicationState != .background else { return }
        let current = generation
        lease = UIApplication.shared.beginBackgroundTask(withName: "MuseMouse supervised screen session") { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                if self.ended { self.releaseGrace(); return }
                self.event?(.pilotGraceExpired)
            }
        }
    }

    func requireTime() throws {
        guard !ended else { throw TapFault.stopped }
        prepareGrace()
        guard running else {
            event?(.pilotTimeUnavailable)
            throw LinkFailure.stopped(.backgroundEnded)
        }
        if processing == nil && !usingGrace {
            usingGrace = true
            event?(.pilotGrace)
        }
    }

    func releaseGrace() {
        generation += 1
        usingGrace = false
        if let start = backgroundSince {
            priorBackground += start.duration(to: .now)
            backgroundSince = nil
        }
        if lease != .invalid { UIApplication.shared.endBackgroundTask(lease); lease = .invalid }
    }

    func finish(success: Bool, expired: Bool, dismissing: Task<Void, Never>? = nil) {
        guard !ended else { return }
        ended = true
        event = nil
        reporting?.cancel()
        reporting = nil
        progress = nil
        submission?.cancel()
        submission = nil
        if let dismissing, lease != .invalid, UIApplication.shared.applicationState == .background {
            // Input and networking have already stopped. Allow the display
            // to close on the existing lease, with a hard upper bound.
            Task { [weak self] in
                await dismissing.value
                self?.releaseGrace()
            }
            Task { [self] in
                try? await Task.sleep(for: .milliseconds(600))
                if lease != .invalid { releaseGrace() }
            }
        } else {
            releaseGrace()
        }
        if let processing {
            processing.expirationHandler = nil
            processing.progress.cancellationHandler = nil
            if expired {
                processing.updateTitle(SessionStatus.outOfTime.title, subtitle: String(localized: "Session ended"))
            }
            if success { processing.progress.completedUnitCount = processing.progress.totalUnitCount }
            processing.setTaskCompleted(success: success)
            self.processing = nil
        }
    }
}
