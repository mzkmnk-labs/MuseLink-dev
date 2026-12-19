// Synthetic loopback companion to session_flow.py. No UI, Keychain or remote host.
import Foundation

#if os(macOS)
enum MuseOrigin {
    static func api(_ record: MusePairingRecord) -> String {
        "http://127.0.0.1:\(Int(CommandLine.arguments[1])!)"
    }
    static func gateway(_ record: MusePairingRecord) -> URLComponents {
        URLComponents(string: "ws://127.0.0.1:\(Int(CommandLine.arguments[1])!)")!
    }
}

enum PairingVault {
    static func store(_ record: MusePairingRecord) -> Bool { fatalError("Unexpected refresh") }
}

@main struct SessionFlow {
    @MainActor static func main() async throws {
        let scenario = CommandLine.arguments[2]
        let record = MusePairingRecord(node_id: "test-node", access_token: "device-test", refresh_token: "unused")
        let live = AsyncStream<Void>.makeStream()
        var marks: [Mark] = []
        var screens = 0
        let session = GadgetSession(record: record, roaming: false) { command in
            switch command {
        case .ownerRequired, .path, .element: return .refused
            case .screen:
                if scenario == "pending" {
                    screens += 1
                    return screens == 1 ? .inputPending : .interrupted(.unknown)
                }
                precondition(marks.last == (screens == 0 ? .live : .pilotSent))
                screens += 1
                precondition(screens <= 2)
                let bytes = Data(repeating: UInt8(screens), count: 118_000)
                return .image(PilotObservation(frame: "00000000000\(screens)", jpeg: bytes,
                                               words: [], remaining: nil, changed: nil))
            case .act:
                precondition(screens == 2 && marks.last == .pilotSent)
                return .refused
            case .finish:
                precondition(marks.last == .refused)
                return .finished
            case .open:
                fatalError("Unexpected open")
            }
        }
        let run = Task {
            defer { live.continuation.finish() }
            try await session.run { mark in
                marks.append(mark)
                if mark == .live { live.continuation.yield() }
            }
        }
        if scenario == "cancel" {
            for await _ in live.stream { break }
            // Allow the session to block in receive() before cancelling it.
            try await Task.sleep(for: .milliseconds(50))
            run.cancel()
        }
        do {
            try await run.value
            precondition(scenario == "ordered" || (scenario == "pending" && screens == 2))
        } catch is CancellationError {
            precondition(scenario == "cancel")
        } catch LinkFailure.stopped(let code) {
            marks.append(code)
        }
        precondition(session.closed)
        // A completed session cannot execute another lookup or replay an action.
        do {
            try await session.run { _ in fatalError("Unexpected replay") }
            fatalError("Session was reused")
        } catch is CancellationError {}
        print(marks.map(\.rawValue).joined(separator: " "))
    }
}
#else
#error("Session fixture requires macOS")
#endif
