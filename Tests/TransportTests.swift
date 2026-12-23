import Foundation
import Network
import Testing
@testable import MuseLink

struct TransportTests {
    @Test func privateAddressBoundaries() {
        for first: UInt8 in [0, 1, 9, 10, 11, 100, 126, 127, 128, 169, 172, 192, 198, 224, 255] {
            for second: UInt8 in [0, 15, 16, 17, 31, 32, 127, 167, 168, 169, 254, 255] {
                let host = NWEndpoint.Host("\(first).\(second).1.2")
                let expected = [10, 127].contains(first) || (first == 172 && (16...31).contains(second))
                    || (first == 192 && second == 168)
                #expect(PrivateNetwork.accepts(host) == expected)
                #expect(PrivateNetwork.loopback(host) == (first == 127))
            }
        }
        for literal in ["::1", "fc00::1", "fdff:ffff::1"] {
            #expect(PrivateNetwork.accepts(NWEndpoint.Host(literal)))
        }
        for literal in ["::", "fe80::42", "fec0::42", "2001:db8::1", "::ffff:203.0.113.1", "localhost", "test.invalid"] {
            #expect(!PrivateNetwork.accepts(NWEndpoint.Host(literal)))
        }
        for literal in ["::ffff:127.0.0.1", "::1%lo0", "localhost", "0.0.0.0", "::", "2001:db8::1"] {
            #expect(throws: Failure.network) { try PrivateNetwork.endpoint(literal) }
        }
    }

    @Test func strictHTTPFraming() throws {
        let host = "127.0.0.1:8765"
        let parts = ["POST /mcp HTTP/1.1", "Host: " + host, "Content-Type: application/json",
                     "Authorization: Bearer " + String(repeating: "a", count: 43), "Content-Length: 64"]
        func parse(_ lines: [String]) throws -> HTTPRequest {
            try HTTPRequest(Data(lines.joined(separator: "\r\n").utf8), authority: host)
        }
        let request = try parse(parts)
        #expect(request.length == 64)
        let invalid = ["Content-Length: 64", "cOntEnt-Length: 0", " authorization: Bearer",
                       "Transfer-Encoding: chunked", "Upgrade: socket", "Expect: 100-continue",
                       "X-Forwarded-Host: proxy", "Origin: null", "Forwarded: for=proxy", "X-Test: a\nb"]
        for header in invalid {
            #expect(throws: HTTPFailure.self) { try parse(parts + [header]) }
        }
        for length in ["-1", "65537", "+10", "0", "1, 1", "1.0"] {
            #expect(throws: HTTPFailure.self) { try parse(parts.dropLast() + ["Content-Length: " + length]) }
        }
        #expect(throws: HTTPFailure.self) { try parse(["POST /mcp?token=invalid HTTP/1.1"] + parts.dropFirst()) }
        #expect(throws: HTTPFailure.self) { try parse(["GET /mcp HTTP/1.1"] + parts.dropFirst()) }
        #expect(throws: HTTPFailure.self) { try parse(parts.filter { !$0.hasPrefix("Authorization") }) }
    }

    @Test func noSelfApprovalOrOtherTokenCancellation() async throws {
        let lab = try Harness()
        let frame = try await lab.launchLab([lab.control("Send")])
        let second = try lab.vault.authenticate(lab.vault.issue("other"))
        let client = Lifetime()
        let call = tap(frame)
        lab.owner.state.withLock { $0.next = .wait }
        let waiting = Task { try await lab.rpc.handle(call, credential: lab.credential, client: client) }
        try await lab.owner.waitForPrompt()
        for method in ["approve", "owner/approve", "approve_action", "unlock", "start"] {
            let message: JSON = ["jsonrpc": "2.0", "id": 2, "method": .string(method)]
            let result = try await lab.rpc.handle(message, credential: lab.credential, client: client)
            #expect(result?["error"]["code"].int == -32601)
        }
        let spoof: JSON = ["jsonrpc": "2.0", "id": 4, "method": "tools/call",
                           "params": ["name": "tap_element", "arguments":
                                        ["frame": .string(frame.id), "element": 1, "approved": true]]]
        let denied = try await lab.rpc.handle(spoof, credential: lab.credential, client: client)
        #expect(denied?["error"]["code"].int == -32602)
        let cancel: JSON = ["jsonrpc": "2.0", "method": "notifications/cancelled", "params": ["requestId": 1]]
        _ = try await lab.rpc.handle(cancel, credential: second, client: client)
        try await Task.sleep(for: .milliseconds(50))
        await #expect(throws: Failure.busy) { try await lab.perform(.screen) }
        _ = try await lab.rpc.handle(cancel, credential: lab.credential, client: client)
        let result = try await waiting.value
        #expect(result?["result"]["structuredContent"]["error"].string == "cancelled")
        #expect(lab.peer.state.withLock { $0.reportCount } == 0)
        await lab.supervisor.stop()
    }

    @Test func revokeDuringLiveHTTPApproval() async throws {
        let lab = try Harness()
        let frame = try await lab.launchLab([lab.control("削除")])
        let http = try HTTPServer(address: "127.0.0.1", port: 0, identity: nil, vault: lab.vault, rpc: lab.rpc)
        try http.start()
        defer { http.stop() }
        let port = try #require(http.port)
        let url = try #require(URL(string: "http://127.0.0.1:\(port)/mcp"))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let call = tap(frame)
        lab.owner.state.withLock { $0.next = .wait }
        let pending = Task { try await post(call, token: lab.token, url: url, session: session) }
        try await lab.owner.waitForPrompt()
        let start = ContinuousClock.now
        try await lab.supervisor.revoke(lab.name)
        let first = try await pending.value
        let elapsed = ContinuousClock.now - start
        #expect(first == nil)
        #expect(elapsed < .seconds(2))
        let next = try await post(call, token: lab.token, url: url, session: session)
        #expect(next == 401)
        #expect(lab.peer.state.withLock { $0.reportCount } == 0)
        #expect(throws: Failure.unauthorized) { try lab.credential.lifetime.check() }
        let ms = elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000
        print("Revoked active HTTP request during owner prompt. Connection closed in \(ms) ms.")
    }

    private func tap(_ frame: Frame) -> JSON {
        ["jsonrpc": "2.0", "id": 1, "method": "tools/call",
         "params": ["name": "tap_element", "arguments": ["frame": .string(frame.id), "element": 1]]]
    }

    private func post(_ message: JSON, token: String, url: URL, session: URLSession) async throws -> Int? {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = try message.data()
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        do {
            let (_, response) = try await session.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode
        } catch let error as URLError where error.code == .networkConnectionLost || error.code == .badServerResponse {
            return nil
        } catch { throw Failure.network }
    }
}
