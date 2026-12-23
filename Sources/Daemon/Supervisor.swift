import Foundation

/// The owner channel is separate from the two MCP transports. A client with a
/// valid token still needs a matching, locally authenticated grant.
actor Supervisor {
    typealias Factory = @Sendable () throws -> any Phone
    private let vault: Vault
    private let audit: Audit
    private let owner: any Owner
    private let factory: Factory
    private var starting: Lifetime?
    private var session: Session?
    private var monitor: Task<Void, Never>?
    private var expiry: Task<Void, Never>?

    init(vault: Vault, audit: Audit, owner: any Owner, factory: @escaping Factory) {
        self.vault = vault
        self.audit = audit
        self.owner = owner
        self.factory = factory
    }

    func start(name: String, apps: [String], seconds: Int, client: Lifetime) async throws {
        guard starting == nil, session == nil else { throw Failure.busy }
        let allowed = Set(apps)
        guard (1...12).contains(allowed.count), allowed.count == apps.count,
              apps.allSatisfy(Safety.validApp), apps.joined().utf8.count <= 450,
              (10...Safety.maxSeconds).contains(seconds) else { throw Failure.invalidArguments }
        let credential = try vault.named(name)
        let attempt = Lifetime()
        starting = attempt
        defer { starting = nil }
        let phone = try factory()
        try audit.log(.grant, .pending)
        do {
            try await owner.confirm(.start(name: name, apps: allowed, seconds: seconds),
                                    whileActive: [credential.lifetime, attempt, client])
            try attempt.check()
            try credential.lifetime.check()
            try client.check()
            let grant = Grant(credential: credential, apps: allowed, seconds: seconds)
            let created = Session(grant: grant, phone: phone, owner: owner, audit: audit)
            let link = await created.maintain()
            if let issue = link.issue { throw issue }
            try attempt.check()
            try grant.check()
            try client.check()
            try audit.log(.grant, .ok)
            session = created
            expiry = Task { [weak self] in
                do { try await Task.sleep(until: grant.deadline, clock: .continuous) }
                catch { return }
                grant.lifetime.end(.expired)
                await self?.finish(created)
            }
            monitor = Task { [weak self] in
                var seconds = 2
                while !Task.isCancelled {
                    do {
                        try await Task.sleep(for: .seconds(seconds))
                        try grant.check()
                    } catch { break }
                    let status = await created.maintain()
                    guard (try? grant.check()) != nil else { break }
                    seconds = status.issue == nil ? 2 : min(10, seconds * 2)
                }
                await self?.finish(created)
            }
        } catch {
            try? audit.log(.grant, .failed, Failure.safe(error))
            await phone.disconnect()
            throw error
        }
    }

    func stop() async {
        starting?.end()
        if let session { await finish(session) }
    }

    func revoke(_ name: String) async throws {
        let credential = try vault.named(name)
        try vault.revoke(name)
        if let session, session.grant.credential === credential { await finish(session) }
        try audit.log(.revoke, .ok)
    }

    private func finish(_ ended: Session) async {
        guard session === ended else { return }
        ended.grant.lifetime.end()
        session = nil
        expiry?.cancel()
        monitor?.cancel()
        expiry = nil
        monitor = nil
        try? audit.log(.stop, .stopped)
        await ended.stop()
    }

    func perform(_ action: Command, credential: Credential, client: Lifetime) async throws -> Outcome {
        try credential.lifetime.check()
        guard let active = session else { throw Failure.sessionRequired }
        guard credential === active.grant.credential else { throw Failure.unauthorized }
        do {
            let outcome = try await active.perform(action, client: client)
            try active.grant.check()
            return outcome
        } catch {
            if (try? active.grant.check()) == nil { await finish(active) }
            throw error
        }
    }
}
