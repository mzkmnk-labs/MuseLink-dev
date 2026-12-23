import Foundation
import Security
import Testing
@testable import MuseLink

/// The certificate is trusted for this test client only. No login keychain
/// items, system trust settings or LAN interfaces participate in this test.
private final class LocalTrust: NSObject, URLSessionDelegate, Sendable {
    let certificate: SecCertificate
    init(_ certificate: SecCertificate) { self.certificate = certificate }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard challenge.protectionSpace.host == "127.0.0.1",
              let trust = challenge.protectionSpace.serverTrust,
              SecTrustSetAnchorCertificates(trust, [certificate] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
              SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess,
              SecTrustEvaluateWithError(trust, nil)
        else { return (.cancelAuthenticationChallenge, nil) }
        return (.useCredential, URLCredential(trust: trust))
    }
}

struct HTTPSTests {
    @Test func authenticatedCallsOverTLS() async throws {
        let lab = try Harness()
        let (identity, cert) = try ephemeralIdentity(in: lab.home)
        let server = try HTTPServer(address: "127.0.0.1", port: 0, identity: "local",
                                    vault: lab.vault, rpc: lab.rpc) { _ in identity }
        try server.start()
        defer { server.stop() }
        let port = try #require(server.port)
        let url = try #require(URL(string: "https://127.0.0.1:\(port)/mcp"))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        let session = URLSession(configuration: configuration, delegate: LocalTrust(cert), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        try await lab.start(DevicePeer.apps)
        func send(_ id: Int, _ tool: String, _ args: JSON) async throws -> JSON {
            var request = URLRequest(url: url)
            let message: JSON = [
                "jsonrpc": "2.0", "id": .integer(id), "method": "tools/call",
                "params": ["name": .string(tool), "arguments": args],
            ]
            request.httpMethod = "POST"
            request.httpBody = try message.data()
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
            request.setValue("Bearer " + lab.token, forHTTPHeaderField: "Authorization")
            do {
                let (data, response) = try await session.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.network }
                let reply = try JSON.parse(data)
                guard reply["id"].int == id, reply["result"]["isError"] == false,
                      reply["result"]["content"].array?.last?["mimeType"] == "image/jpeg"
                else { throw Failure.protocolMismatch }
                return reply["result"]["structuredContent"]
            } catch let failure as Failure { throw failure }
            catch { throw Failure.network }
        }
        let launch = try await send(1, "launch_app", ["app": .string(DevicePeer.maps)])
        let focus = try await send(2, "tap_element", ["frame": launch["frame"], "element": 1])
        let input = try await send(3, "type_text", ["frame": focus["frame"], "text": "東京駅"])
        let screen = try await send(4, "screen", [:])
        #expect(focus["can_type"].bool == true)
        #expect(input["verification"].string == "matched")
        #expect(screen["session"] == launch["session"])
        #expect(lab.peer.state.withLock { $0.inputCount } == 2)
        await lab.supervisor.stop()
    }

    private func ephemeralIdentity(in home: Home) throws -> (SecIdentity, SecCertificate) {
        func generate(_ args: [String]) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
            process.arguments = args
            process.currentDirectoryURL = home.directory
            process.environment = ["HOME": home.directory.path, "PATH": "/usr/bin:/bin"]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw Failure.tlsIdentity }
        }
        let config = """
        [req]
        prompt = no
        distinguished_name = subject
        x509_extensions = server
        [subject]
        CN = localhost
        [server]
        basicConstraints = critical, CA:TRUE
        keyUsage = critical, digitalSignature, keyEncipherment, keyCertSign
        extendedKeyUsage = serverAuth
        subjectAltName = IP:127.0.0.1
        """
        try Home.create(home.path("local.conf"), data: Data(config.utf8))
        try generate(["req", "-batch", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
                      "-sha256", "-config", "local.conf", "-keyout", "temporary.key", "-outform", "DER", "-out", "cert"])
        try generate(["rsa", "-in", "temporary.key", "-outform", "DER", "-out", "private"])
        let attrs = [kSecAttrKeyClass: kSecAttrKeyClassPrivate, kSecAttrKeyType: kSecAttrKeyTypeRSA]
        let keyData = try Data(contentsOf: home.directory.appendingPathComponent("private"))
        let certData = try Data(contentsOf: home.directory.appendingPathComponent("cert"))
        guard let key = SecKeyCreateWithData(keyData as CFData, attrs as CFDictionary, nil),
              let cert = SecCertificateCreateWithData(nil, certData as CFData),
              let identity = SecIdentityCreate(nil, cert, key) else { throw Failure.tlsIdentity }
        return (identity, cert)
    }
}
