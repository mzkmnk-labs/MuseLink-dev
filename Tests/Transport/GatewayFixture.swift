// Compiled as an isolated command-line client, never linked into MuseMouse.
// Replace only the two origins and Keychain. Authentication, all requests,
// URLSession, redirect handling, Noise and registration are production code.
import Foundation

#if os(macOS)
enum MuseOrigin {
    static let port = Int(CommandLine.arguments[1])!
    static func api(_ record: MusePairingRecord) -> String { "http://127.0.0.1:\(port)" }
    static func gateway(_ record: MusePairingRecord) -> URLComponents {
        URLComponents(string: "ws://127.0.0.1:\(port)")!
    }
}

enum PairingVault {
    static func store(_ record: MusePairingRecord) -> Bool {
        // Only an expired device lookup can rotate this synthetic pair.
        let scenario = CommandLine.arguments[2]
        precondition(["refresh", "refresh-expired", "refresh-store"].contains(scenario))
        precondition(record.access_token == "mock-next" && record.refresh_token == "next-test")
        return scenario != "refresh-store"
    }
}

@main struct GatewayFixture {
    @MainActor static func main() async throws {
        let scenario = CommandLine.arguments[2]
        // These preferences belong only to this fixture executable.
        UserDefaults.standard.removeObject(forKey: "muse-link.wake-hold.v1")
        defer { UserDefaults.standard.removeObject(forKey: "muse-link.wake-hold.v1") }
        let record = MusePairingRecord(node_id: "test-node", access_token: "device-test",
                                       refresh_token: "not-used")
        for _ in 0..<(["repeat", "roam-cached"].contains(scenario) ? 2 : 1) {
            let connection = GadgetSession(record: record, roaming: scenario.hasPrefix("roam-")) { _ in
                fatalError("unexpected screen command")
            }
            var marks: [Mark] = []
            do {
                try await connection.run { code in
                    marks.append(code)
                    if code == .live || (scenario == "stop" && code == .reconnecting) { connection.close() }
                }
                exit(2)
            } catch LinkFailure.stopped(let code) { marks.append(code) }
            catch is CancellationError {
                guard marks.last == .live || (scenario == "stop" && marks.last == .reconnecting) else { exit(3) }
            }
            guard connection.closed else { exit(4) }
            print(marks.map(\.rawValue).joined(separator: " "))
        }
    }
}
#else
#error("Test fixture requires macOS")
#endif
