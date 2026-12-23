import Foundation

final class Grant: Sendable {
    let id = UUID().uuidString
    let lifetime = Lifetime()
    let credential: Credential
    let apps: Set<String>
    let deadline: ContinuousClock.Instant

    init(credential: Credential, apps: Set<String>, seconds: Int) {
        self.credential = credential
        self.apps = apps
        deadline = .now + .seconds(seconds)
    }

    func check(reserve: Duration = .zero) throws {
        try credential.lifetime.check()
        try lifetime.check()
        guard ContinuousClock.now + reserve < deadline else { throw Failure.expired }
    }
}

actor Session {
    nonisolated let grant: Grant
    private let owner: any Owner
    private let phone: any Phone
    private let audit: Audit
    private var target: String?
    private var last: Frame?
    private var busy = false
    private var lastStatus: LinkStatus?

    init(grant: Grant, phone: any Phone, owner: any Owner, audit: Audit) {
        self.grant = grant
        self.phone = phone
        self.owner = owner
        self.audit = audit
    }

    func stop() async {
        grant.lifetime.end()
        last = nil
        await phone.disconnect()
    }

    /// A read-only reconnect neither changes the grant nor repeats a command.
    func maintain() async -> LinkStatus {
        if busy, let lastStatus { return lastStatus }
        let current = await phone.status()
        record(current)
        if let issue = current.issue, Self.endsGrant(issue) { grant.lifetime.end(issue) }
        return current
    }

    private func record(_ current: LinkStatus) {
        guard lastStatus != current else { return }
        // A screen can already have recovered the channel ahead of the monitor.
        if current.issue != nil || last?.observation.generation != current.generation { last = nil }
        lastStatus = current
        try? audit.log(.link, current.issue == nil ? .ok : .failed, current.issue)
    }

    private static func endsGrant(_ failure: Failure) -> Bool {
        switch failure {
        case .outcomeUnknown, .locked, .lockUnknown, .foreground, .protectedScreen,
             .pairingRequired, .developerMode, .wrongVersion, .expired: true
        default: false
        }
    }

    func perform(_ action: Command, client: Lifetime) async throws -> Outcome {
        try grant.check()
        try client.check()
        guard !busy else { throw Failure.busy }
        busy = true
        defer { busy = false }
        try audit.log(action.kind, .began)
        do {
            var outcome = try await run(action, client: client)
            try client.check()
            try grant.check()
            outcome.session = grant.id
            outcome.remaining = max(0, Int(ContinuousClock.now.duration(to: grant.deadline).components.seconds))
            do {
                switch outcome.verification {
                case .different: try audit.log(action.kind, .failed, .different)
                case .unavailable: try audit.log(action.kind, .failed, .unverified)
                default: try audit.log(action.kind, .ok)
                }
            } catch {
                if outcome.inputPerformed { throw Failure.outcomeUnknown }
                throw Failure.storage
            }
            return outcome
        } catch {
            let failure = Failure.safe(error)
            if Self.endsGrant(failure) {
                grant.lifetime.end(failure)
                last = nil
            }
            try? audit.log(action.kind, .failed, failure)
            throw failure
        }
    }

    private func run(_ command: Command, client: Lifetime) async throws -> Outcome {
        let check: Check = { [grant] in
            try client.check()
            try grant.check()
        }
        switch command {
        case .status:
            let current = await phone.status()
            record(current)
            if let issue = current.issue, Self.endsGrant(issue) { throw issue }
            return Outcome(status: current)
        case .screen, .wait:
            guard let target else { throw Failure.launchRequired }
            if case .wait(let duration) = command {
                guard (1...10_000).contains(duration) else { throw Failure.invalidArguments }
                let end = ContinuousClock.now + .milliseconds(duration)
                while ContinuousClock.now < end {
                    try check()
                    try await Task.sleep(until: min(end, .now + .milliseconds(50)), clock: .continuous)
                }
            }
            let frame = try await read(target, check: check)
            last = frame
            return Outcome(screen: frame)
        case let .launch(app, id):
            guard grant.apps.contains(app), Safety.validApp(app) else { throw Failure.appNotAllowed }
            if target == nil {
                guard id == nil else { throw Failure.stale }
                return try await submit(.launch(app), previous: nil, client: client)
            }
            guard let id else { throw Failure.stale }
            return try await change(command, id: id, client: client)
        case .tap(let id, _), .point(let id, _), .swipe(let id, _, _, _), .type(let id, _):
            return try await change(command, id: id, client: client)
        }
    }

    private func change(_ action: Command, id: String, client: Lifetime) async throws -> Outcome {
        guard let previous = last, id == previous.id, let target else { throw Failure.stale }
        last = nil
        let issued = previous.observation.captured
        let recheck: Check = { [grant] in
            try client.check()
            try grant.check(reserve: Safety.reserve)
            guard ContinuousClock.now - issued < Safety.frameLifetime else { throw Failure.stale }
        }
        try recheck()
        let input: Input
        var risk: Risk?
        if case .launch(let app, _) = action { input = .launch(app) }
        else { (input, risk) = try Safety.review(action, frame: previous) }
        if let risk {
            let contact: Point?
            switch input {
            case .tap(let p, _), .swipe(let p, _, _): contact = p
            default: contact = nil
            }
            try audit.log(.approval, .pending)
            let decision = Decision.perform(app: target, action: action.kind, risk: risk, point: contact)
            do {
                try await owner.confirm(decision, whileActive: [client, grant.lifetime, grant.credential.lifetime])
                try recheck()
                try audit.log(.approval, .ok)
            } catch {
                try? audit.log(.approval, .failed, Failure.safe(error))
                throw error
            }
        }
        let fresh = try await phone.observe(app: target, check: recheck)
        try Safety.verify(previous.observation, fresh)
        try recheck()
        return try await submit(input, previous: fresh, client: client, issued: issued)
    }

    private func submit(_ input: Input, previous: Observation?, client: Lifetime,
                        issued: ContinuousClock.Instant? = nil) async throws -> Outcome {
        let check: Check = { [grant] in
            try client.check()
            try grant.check(reserve: Safety.reserve)
            if let issued, ContinuousClock.now - issued >= Safety.frameLifetime { throw Failure.stale }
        }
        try check()
        try await phone.apply(input, expected: previous, check: check)
        if case .launch(let app) = input { target = app }
        guard let target else { throw Failure.outcomeUnknown }
        let observe: Check = { [grant] in try client.check(); try grant.check() }
        // Only observations are repeated while a newly launched UI settles.
        // An accepted gesture must never become eligible for a retry.
        var result = Outcome(inputPerformed: true)
        let until = ContinuousClock.now + .seconds(4)
        do {
            try audit.log(input.kind, .committed)
            try await Task.sleep(for: .milliseconds(200))
            while true {
                try observe()
                do {
                    let frame = try await read(target, check: observe)
                    result.screen = frame
                    switch input {
                    case .replace(let text):
                        result.verification = .unavailable
                        if let previous, let old = try? Safety.focused(previous.tree),
                           let field = try? Safety.focused(frame), old.id == field.id,
                           let value = field.value {
                            result.verification = value == text ? .matched : .different
                        }
                        if result.verification != .matched, ContinuousClock.now < until {
                            try await Task.sleep(for: .milliseconds(170))
                            continue
                        }
                    default: break
                    }
                    last = frame
                    return result
                } catch let failure as Failure where [.foreground, .accessibility, .stale].contains(failure)
                            && ContinuousClock.now < until {
                    try await Task.sleep(for: .milliseconds(180))
                }
            }
        } catch {
            last = nil
            throw Failure.outcomeUnknown
        }
    }

    private func read(_ app: String, check: @escaping Check) async throws -> Frame {
        try check()
        let observation = try await phone.observe(app: app, check: check)
        guard observation.tree.app == app, grant.apps.contains(app) else { throw Failure.foreground }
        try check()
        return try Safety.frame(observation)
    }
}

extension Input {
    var kind: AuditKind {
        switch self {
        case .launch: .launch
        case .tap: .tap
        case .swipe: .swipe
        case .replace: .type
        }
    }
}
