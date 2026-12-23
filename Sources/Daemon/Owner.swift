import Foundation
import LocalAuthentication

enum Decision: Sendable {
    case start(name: String, apps: Set<String>, seconds: Int)
    case perform(app: String, action: AuditKind, risk: Risk, point: Point?)

    var reason: String {
        switch self {
        case let .start(name, apps, seconds):
            return "Let \(name) view and control \(apps.sorted().joined(separator: ", ")) for \(seconds) seconds. Typing replaces the phone clipboard."
        case let .perform(app, action, risk, point):
            let contact = point.map { " at (\(Int($0.x)), \(Int($0.y)))" } ?? ""
            return "Check the iPhone. Allow one \(action.rawValue)\(contact) in \(app)? Possible effect — \(risk.rawValue)."
        }
    }
}

protocol Owner: Sendable {
    func confirm(_ decision: Decision, whileActive: [Lifetime]) async throws
}

struct LocalOwner: Owner {
    /// Invalidation is the only operation allowed from a cancellation callback.
    private final class Prompt: @unchecked Sendable {
        let context = LAContext()
        func cancel() { context.invalidate() }
    }

    func confirm(_ decision: Decision, whileActive lifetimes: [Lifetime]) async throws {
        let prompt = Prompt()
        let context = prompt.context
        context.touchIDAuthenticationAllowableReuseDuration = 0
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { throw Failure.ownerRequired }
        var watches: [(Lifetime, UUID)] = []
        defer {
            for (lifetime, key) in watches { lifetime.remove(key) }
            prompt.cancel()
        }
        for lifetime in lifetimes {
            let key = try lifetime.watch { prompt.cancel() }
            watches.append((lifetime, key))
        }
        let start = ContinuousClock.now
        let timer = Task {
            try await Task.sleep(for: .seconds(25))
            prompt.cancel()
        }
        defer { timer.cancel() }
        let success: Bool
        do {
            success = try await withTaskCancellationHandler {
                try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: decision.reason)
            } onCancel: { prompt.cancel() }
        } catch {
            for lifetime in lifetimes { try lifetime.check() }
            if ContinuousClock.now - start >= .seconds(25) { throw Failure.approvalTimeout }
            throw Failure.denied
        }
        for lifetime in lifetimes { try lifetime.check() }
        guard ContinuousClock.now - start < .seconds(25) else { throw Failure.approvalTimeout }
        guard success else { throw Failure.denied }
    }
}
