import Foundation
import Testing
@testable import MuseLink

struct ExerciseTests {
    /// Drive the same binary and exercise script as the supervised run. Only the
    /// owner and the far ends of the developer-service channels are synthetic.
    @Test func repeatedOperationsAcrossRoutes() async throws {
        let lab = try Harness()
        try await lab.start(DevicePeer.apps)
        let local = try LocalServer(home: lab.home, vault: lab.vault, audit: lab.audit,
                                    supervisor: lab.supervisor, rpc: lab.rpc)
        local.start()
        defer { local.stop() }
        let path = lab.home.path("client.token")
        try Home.create(path, data: Data(lab.token.utf8))
        let counts = try await Task.detached {
            try exercise(lab, path: path)
        }.value
        await lab.supervisor.stop()
        #expect(counts == 8)
        #expect(lab.owner.state.withLock { $0.starts } == 1)
        #expect(lab.peer.state.withLock { $0.launches } == 30)
        #expect(lab.peer.state.withLock { $0.inputCount } == 50)
        #expect(lab.peer.state.withLock { $0.sessions } == 2)
        #expect(lab.owner.state.withLock { $0.risks.isEmpty })
    }

    private func exercise(_ lab: Harness, path: String) throws -> Int {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let env = ProcessInfo.processInfo.environment
        let binary = env["MUSELINK_TEST_BINARY"] ?? root.appendingPathComponent(".build/debug/muselink").path
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-B", root.appendingPathComponent("scripts/exercise.py").path,
                             "--binary", binary, "--token-file", path, "--handoff"]
        process.environment = ["MUSELINK_HOME": lab.home.directory.path, "PATH": "/usr/bin:/bin", "PYTHONUTF8": "1"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 120, execute: timer)
        defer { timer.cancel() }
        var report = Data()
        var handedOff = false
        while true {
            let chunk = output.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            report.append(chunk)
            if !handedOff, report.range(of: Data("Disconnect USB now".utf8)) != nil {
                lab.peer.state.withLock { $0.route = .wifi }
                handedOff = true
                try input.fileHandleForWriting.write(contentsOf: Data([10]))
            }
        }
        process.waitUntilExit()
        let result = String(decoding: report, as: UTF8.self)
        let counts = result.components(separatedBy: " 10/10 (100%)").count - 1
        guard process.terminationStatus == 0, handedOff, result.contains("Same grant on Wi-Fi observed"),
              counts == 8 else { throw Failure.unverified }
        print("Synthetic USB to Wi-Fi, one grant. Each launch, tap, readback and full round passed 10/10.")
        return counts
    }
}
