import Foundation
import Synchronization
@testable import MuseLink

/// Approval decisions live on the test side of the owner boundary only.
final class TestOwner: Owner {
    enum Reply: Sendable {
        case decline, allowOnce, wait
    }

    struct State: Sendable {
        var starts = 0
        var risks: [Risk] = []
        var next = Reply.decline
        var onPrompt: (@Sendable () -> Void)?
    }

    let state = Mutex(State())

    func confirm(_ decision: Decision, whileActive lifetimes: [Lifetime]) async throws {
        switch decision {
        case .start: state.withLock { $0.starts += 1 }
        case .perform(_, _, let risk, _):
            let (reply, onPrompt) = state.withLock { state in
                state.risks.append(risk)
                defer { state.next = .decline; state.onPrompt = nil }
                return (state.next, state.onPrompt)
            }
            onPrompt?()
            switch reply {
            case .decline: throw Failure.denied
            case .allowOnce: break
            case .wait:
                for _ in 0..<500 {
                    try await Task.sleep(for: .milliseconds(10))
                    for lifetime in lifetimes { try lifetime.check() }
                }
                throw Failure.approvalTimeout
            }
        }
    }

    func waitForPrompt() async throws {
        for _ in 0..<300 {
            if state.withLock({ !$0.risks.isEmpty }) { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw Failure.timeout
    }
}

final class Harness: Sendable {
    let home: Home
    let vault: Vault
    let credential: Credential
    let token: String
    let peer: DevicePeer
    let owner = TestOwner()
    let audit: Audit
    let supervisor: Supervisor
    let rpc: RPC
    let name = "fixture"

    init() throws {
        let directory = URL(fileURLWithPath: "/tmp/ml-" + UUID().uuidString, isDirectory: true)
        home = try Home(directory)
        vault = try Vault(home: home)
        token = try vault.issue(name)
        credential = try vault.authenticate(token)
        let phone = try DevicePeer()
        peer = phone
        audit = Audit(home)
        supervisor = Supervisor(vault: vault, audit: audit, owner: owner) { try phone.phone() }
        rpc = RPC(supervisor)
    }

    deinit { try? FileManager.default.removeItem(at: home.directory) }

    func start(_ apps: [String] = [DevicePeer.lab], seconds: Int = 180) async throws {
        try await supervisor.start(name: name, apps: apps, seconds: seconds, client: Lifetime())
    }

    func perform(_ command: Command, client: Lifetime = Lifetime()) async throws -> Outcome {
        try await supervisor.perform(command, credential: credential, client: client)
    }

    func frame(_ command: Command = .screen) async throws -> Frame {
        guard let frame = try await perform(command).screen else { throw Failure.capture }
        return frame
    }

    func control(_ label: String, y: Double = 350, id: UInt64 = 2) -> Element {
        Element(id: id, parent: 0, bounds: Box(x: 20, y: y, width: 150, height: 60),
                role: "UIButton", label: label)
    }

    func launchLab(_ controls: [Element]) async throws -> Frame {
        peer.state.withLock { $0.extra = controls }
        try await start()
        return try await frame(.launch(DevicePeer.lab, nil))
    }
}
