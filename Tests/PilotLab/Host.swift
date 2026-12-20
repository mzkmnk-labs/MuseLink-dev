import SwiftUI

/// Standalone test host for the real SwiftUI session. There is no consent
/// bypass in MuseMouse. This target can launch only the artificial fixtures.
@main struct PilotLab: App {
    @Environment(\.scenePhase) private var phase
    @State private var owner: PilotSession?

    var body: some Scene {
        WindowGroup {
            VStack(spacing: 18) {
                Text("MusePilot").font(.largeTitle.bold())
                Text("Simulator only · Image Lab")
                Text("Offline SDK peer").foregroundStyle(.secondary)
            }
            .task {
                guard owner == nil, let ticket = TapTicket.Offer(ProcessInfo.processInfo.environment[PilotBox.offerKey])
                else { return }
                try? await Task.sleep(for: .milliseconds(650))
                let flag = FileManager.default.temporaryDirectory.appendingPathComponent("multi-app")
                let automatic = FileManager.default.fileExists(atPath: flag.path)
                let simulate = flag.deletingLastPathComponent().appendingPathComponent("short-report")
                let short = FileManager.default.fileExists(atPath: simulate.path)
                owner = PilotSession(target: automatic ? nil : .board, steps: [], offer: ticket, journal: Journal(),
                                     reportDelay: short ? .milliseconds(100) : .seconds(12), dismissed: {})
                _ = owner?.present()
            }
            .onChange(of: phase) { _, next in
                if next == .background { owner?.leave() }
                if next == .active { owner?.resume() }
            }
        }
    }
}

// Substitute login and the WebSocket ONLY in this Simulator test binary.
// Pass encrypted frames through the test app's tmp folder. No listener,
// account, redirect, external server, Keychain access or app-group entitlement.
enum PairingVault {
    static func load() -> Bool? { true }
    static func forget() -> Bool { false }
}

@MainActor final class GadgetSession {
    private let pilot: (PilotCommand) async -> PilotReply
    private let roaming: Bool
    private var closed = false
    private var stalled: CheckedContinuation<Void, Never>?
    private var outgoing = 0
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pilot-lab")

    init(record: Bool, roaming: Bool, pilot: @escaping (PilotCommand) async -> PilotReply) {
        self.pilot = pilot
        self.roaming = roaming
    }

    func close() {
        closed = true
        stalled?.resume()
        stalled = nil
    }

    private func line(_ value: String) throws {
        try Data((value + "\n").utf8).write(to: directory.appendingPathComponent("out-\(outgoing)"), options: .atomic)
        outgoing += 1
    }

    private func send(_ data: Data) throws { try line(data.base64EncodedString()) }

    private func next(_ index: Int) async throws -> Data {
        let url = directory.appendingPathComponent("in-\(index)")
        let deadline = ContinuousClock.now + .seconds(36)
        while !closed && .now < deadline {
            if let data = try? Data(contentsOf: url), let frame = Data(base64Encoded: data) {
                try FileManager.default.removeItem(at: url)
                return frame
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw TapFault.timeout
    }

    func run(report: (Mark) -> Void) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let scenario = directory.deletingLastPathComponent().appendingPathComponent("finish-test")
        if let mode = try? String(contentsOf: scenario, encoding: .utf8) {
            try await finishTest(mode, report: report)
            return
        }
        // Simulate a failed optional wake, then delayed registration.
        // The HTTP codes and backoff are tested separately in gateway.py.
        let flag = FileManager.default.temporaryDirectory.appendingPathComponent("wake-unavailable")
        if roaming && FileManager.default.fileExists(atPath: flag.path) {
            report(.gateway502)
            report(.waking)
            report(.wakeUnavailable)
            report(.reconnecting)
            try await Task.sleep(for: .seconds(4))
        }
        let channel = MuseChannel(roaming: roaming)
        try send(channel.begin())
        try send(channel.authenticate(try await next(0)))
        report(.registering)
        for frame in try channel.register(node: "pilot-test") { try send(frame) }
        for index in 1...400 {
            let delivery = try channel.receive(try await next(index))
            if delivery.registered { report(.live) }
            for reply in delivery.packets { try send(reply) }
            var finished = false
            for (id, command) in delivery.pilotSteps {
                let reply = await pilot(command)
                for packet in try channel.reportPilot(reply, for: id) { try send(packet) }
                switch reply {
                case .image: report(.pilotSent)
                case .inputPending: report(.pilotPendingSent)
                case .finished, .ownerRequired, .timeLimit, .interrupted: finished = true
                default: break
                }
            }
            try line("done")
            if finished { return }
        }
        throw TapFault.invalid
    }

    // Substitute only the peer. Start each run without a frame, exercise the
    // real Runner, then probe the command callback while the reply is in flight.
    private func finishTest(_ mode: String, report: (Mark) -> Void) async throws {
        report(.live)
        guard case .chooseApp = await pilot(.screen) else { throw TapFault.invalid }
        if mode == "--finish-declined" {
            guard case .finished = await pilot(.finish(nil, .declined)) else { throw TapFault.invalid }
        } else {
            guard case .image(let first) = await pilot(.open(nil, PilotTarget.board.rawValue)),
                  first.delta?.reset == true, first.changed == nil else { throw TapFault.invalid }
            report(.pilotSent)
            guard case .finished = await pilot(.finish(first.frame, .complete)) else { throw TapFault.invalid }
        }
        guard case .refused = await pilot(.screen), !closed else { throw TapFault.invalid }
        switch mode {
        case "--finish-stalled":
            // Cancellation alone cannot unblock this write. close() must.
            await withCheckedContinuation { stalled = $0 }
            try line("closed")
        case "--finish-dropped", "--finish-declined": throw LinkFailure.stopped(.disconnected)
        case "--finish-next": try await Task.sleep(for: .milliseconds(300))
        default: throw TapFault.invalid
        }
    }
}
