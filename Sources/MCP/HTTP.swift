import Foundation
import Network
import Security
import Synchronization

enum PrivateNetwork {
    static func endpoint(_ address: String) throws -> NWEndpoint.Host {
        // Parse the literal before NWEndpoint normalizes IPv4-mapped IPv6.
        // The Host header must have the same address family as the listener.
        let host: NWEndpoint.Host
        if address.contains(":"), !address.contains("%"), let value = IPv6Address(address) {
            host = .ipv6(value)
        } else if let value = IPv4Address(address), !address.contains("%") {
            host = .ipv4(value)
        } else { throw Failure.network }
        guard accepts(host) else { throw Failure.network }
        return host
    }

    static func accepts(_ host: NWEndpoint.Host) -> Bool {
        switch host {
        case .ipv4(let address):
            let b = [UInt8](address.rawValue)
            guard b.count == 4 else { return false }
            return b[0] == 127 || b[0] == 10 || (b[0] == 172 && (16...31).contains(b[1]))
                || (b[0] == 192 && b[1] == 168)
        case .ipv6(let address):
            return address == .loopback || address.rawValue.first.map { $0 & 0xfe == 0xfc } == true
        default: return false
        }
    }

    static func loopback(_ host: NWEndpoint.Host) -> Bool {
        switch host {
        case .ipv4(let address): address.rawValue.first == 127
        case .ipv6(let address): address == .loopback
        default: false
        }
    }

    static func lookupIdentity(_ label: String) throws -> SecIdentity {
        let query: [CFString: Any] = [
            kSecClass: kSecClassIdentity, kSecAttrLabel: label,
            kSecReturnRef: true, kSecMatchLimit: kSecMatchLimitAll,
        ]
        var matches: CFTypeRef?
        guard !label.isEmpty, SecItemCopyMatching(query as CFDictionary, &matches) == errSecSuccess,
              let items = matches as? [SecIdentity], items.count == 1 else { throw Failure.tlsIdentity }
        return items[0]
    }

    static func tls(_ item: SecIdentity) throws -> NWProtocolTLS.Options {
        guard let identity = sec_identity_create(item) else { throw Failure.tlsIdentity }
        let options = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(options.securityProtocolOptions, identity)
        sec_protocol_options_set_min_tls_protocol_version(options.securityProtocolOptions, .TLSv12)
        sec_protocol_options_add_tls_application_protocol(options.securityProtocolOptions, "http/1.1")
        return options
    }
}

enum HTTPFailure: Int, Error {
    case bad = 400, unauthorized = 401, denied = 403, missing = 404, method = 405
    case length = 411, large = 413, media = 415, unavailable = 503
}

/// One bounded HTTP/1.1 message per connection. Do not combine duplicate
/// headers, accept proxy identity, or allow a second interpretation of length.
struct HTTPRequest {
    let headers: [String: String]
    let secret: String
    let length: Int

    init(_ bytes: Data, authority: String) throws {
        guard bytes.count <= 8192, bytes.allSatisfy({ (32...126).contains($0) || [9, 10, 13].contains($0) }),
              let text = String(data: bytes, encoding: .ascii) else { throw HTTPFailure.bad }
        let lines = text.components(separatedBy: "\r\n")
        guard let line = lines.first, lines.count < 64 else { throw HTTPFailure.bad }
        let parts = line.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[2] == "HTTP/1.1" else { throw HTTPFailure.bad }
        guard parts[1] == "/mcp" else { throw HTTPFailure.missing }
        var parsed: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":"), !line.contains("\r"), !line.contains("\n") else { throw HTTPFailure.bad }
            let key = line[..<colon].lowercased()
            guard key.wholeMatch(of: /[a-z0-9-]+/) != nil, parsed[key] == nil else { throw HTTPFailure.bad }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            parsed[key] = value
        }
        guard parsed["host"]?.lowercased() == authority.lowercased(), parsed["origin"] == nil,
              parsed["forwarded"] == nil, !parsed.keys.contains(where: { $0.hasPrefix("x-forwarded-") })
        else { throw HTTPFailure.denied }
        guard parts[0] == "POST" else { throw HTTPFailure.method }
        guard parsed["transfer-encoding"] == nil, parsed["content-encoding"] == nil,
              parsed["upgrade"] == nil, parsed["expect"] == nil else { throw HTTPFailure.bad }
        guard let auth = parsed["authorization"], auth.prefix(7).lowercased() == "bearer ", auth.utf8.count == 50
        else { throw HTTPFailure.unauthorized }
        guard let count = parsed["content-length"], count.wholeMatch(of: /[0-9]+/) != nil,
              let size = Int(count), size > 0 else { throw HTTPFailure.length }
        guard size <= 65_536 else { throw HTTPFailure.large }
        guard parsed["content-type"]?.lowercased().split(separator: ";").first?.trimmingCharacters(in: .whitespaces)
                == "application/json" else { throw HTTPFailure.media }
        length = size
        headers = parsed
        secret = String(auth.dropFirst(7))
    }

    func validate(_ body: JSON) throws {
        let version = headers["mcp-protocol-version"]
        let declared = body["params"]["_meta"]["io.modelcontextprotocol/protocolVersion"].string
        let method = body["method"].string
        let name = method == "resources/read" ? body["params"]["uri"].string : body["params"]["name"].string
        if version == RPC.current || declared != nil || method == "server/discover" {
            let named = ["tools/call", "resources/read", "prompts/get"].contains(method)
            guard version == declared, version != nil, headers["mcp-method"] == method, method != nil,
                  !named || (name != nil && headers["mcp-name"] == name) else { throw HTTPFailure.bad }
        }
        guard headers["mcp-method"].map({ $0 == method }) ?? true,
              headers["mcp-name"].map({ $0 == name }) ?? true,
              !headers.keys.contains(where: { $0.hasPrefix("mcp-param-") }) else { throw HTTPFailure.bad }
    }
}

final class HTTPServer: Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "MuseLink.http", qos: .userInitiated)
    private let clients = Mutex<[UUID: NWConnection]>([:])
    private let host: String
    private let vault: Vault
    private let rpc: RPC
    var port: UInt16? { listener.port?.rawValue }

    init(address: String, port: UInt16, identity: String?, vault: Vault, rpc: RPC,
         lookup: (String) throws -> SecIdentity = PrivateNetwork.lookupIdentity) throws {
        let endpoint = try PrivateNetwork.endpoint(address)
        guard PrivateNetwork.loopback(endpoint) || identity != nil else { throw Failure.tlsIdentity }
        let tls = try identity.map { try PrivateNetwork.tls(lookup($0)) }
        let params = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        params.requiredLocalEndpoint = .hostPort(host: endpoint, port: NWEndpoint.Port(rawValue: port) ?? .any)
        params.includePeerToPeer = false
        listener = try NWListener(using: params)
        self.vault = vault
        self.rpc = rpc
        host = address.contains(":") ? "[\(address)]" : address
    }

    func start() throws {
        let ready = DispatchSemaphore(value: 0)
        let success = Mutex(false)
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: success.withLock { $0 = true }; ready.signal()
            case .failed, .cancelled: ready.signal()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.forceCancel(); return }
            self.accept(connection)
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success, success.withLock({ $0 }), port != nil
        else { listener.cancel(); throw Failure.network }
    }

    func stop() {
        listener.cancel()
        let affected = clients.withLock { Array($0.values) }
        for client in affected { client.forceCancel() }
    }

    private func accept(_ connection: NWConnection) {
        guard case .hostPort(let source, _) = connection.endpoint,
              PrivateNetwork.accepts(source), let port else { connection.forceCancel(); return }
        let id = UUID()
        let admitted = clients.withLock { clients in
            guard clients.count < 32 else { return false }
            clients[id] = connection
            return true
        }
        guard admitted else { connection.forceCancel(); return }
        let client = Lifetime()
        connection.stateUpdateHandler = { state in
            switch state {
            case .failed, .cancelled: client.end()
            default: break
            }
        }
        connection.start(queue: queue)
        Task {
            defer {
                clients.withLock { $0[id] = nil }
                client.end()
                connection.cancel()
            }
            await serve(connection, client: client, authority: "\(host):\(port)")
        }
    }

    private func serve(_ connection: NWConnection, client: Lifetime, authority: String) async {
        let timer = Task {
            try await Task.sleep(for: .seconds(10))
            connection.forceCancel()
        }
        defer { timer.cancel() }
        do {
            var bytes = Data()
            let separator = Data("\r\n\r\n".utf8)
            while bytes.range(of: separator) == nil {
                guard bytes.count <= 8192 else { throw HTTPFailure.large }
                bytes.append(try await read(connection))
            }
            guard let boundary = bytes.range(of: separator) else { throw HTTPFailure.bad }
            let request = try HTTPRequest(bytes.prefix(upTo: boundary.lowerBound), authority: authority)
            guard let token = try? vault.authenticate(request.secret) else { throw HTTPFailure.unauthorized }
            let subscription = try token.lifetime.watch {
                client.end(.unauthorized)
                connection.forceCancel()
            }
            defer { token.lifetime.remove(subscription) }
            var payload = Data(bytes[boundary.upperBound...])
            while payload.count < request.length { payload.append(try await read(connection)) }
            guard payload.count == request.length else { throw HTTPFailure.bad }
            timer.cancel()
            let work = Task {
                try await Task.sleep(for: .seconds(80))
                client.end(.timeout)
                connection.forceCancel()
            }
            defer { work.cancel() }
            guard let message = try? JSON.parse(payload) else {
                try await reply(connection, code: 400, body: RPC.error(.null, -32700, "Parse error"))
                return
            }
            if let version = request.headers["mcp-protocol-version"], !RPC.versions.contains(version) {
                try await reply(connection, code: 400, body: RPC.unsupported(message["id"], requested: version))
                return
            }
            do { try request.validate(message) }
            catch {
                try await reply(connection, code: 400, body: RPC.error(message["id"], -32020, "Header mismatch"))
                return
            }
            // A further byte is pipelining. EOF during a prompt also cancels it.
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, _ in
                client.end()
            }
            let answer = try await rpc.handle(message, credential: token, client: client)
            try token.lifetime.check()
            try client.check()
            var code = answer == nil ? 202 : 200
            if request.headers["mcp-protocol-version"] == RPC.current, let error = answer?["error"]["code"].int {
                code = error == -32601 ? 404 : 400
            }
            try await reply(connection, code: code, body: answer)
        } catch let failure as HTTPFailure {
            try? await reply(connection, code: failure.rawValue, body: nil)
        } catch { connection.forceCancel() }
    }

    private func read(_ connection: NWConnection) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { bytes, _, _, _ in
                if let bytes, !bytes.isEmpty { continuation.resume(returning: bytes) }
                else { continuation.resume(throwing: Failure.network) }
            }
        }
    }

    private func reply(_ connection: NWConnection, code: Int, body: JSON?) async throws {
        let data = try body?.data() ?? Data()
        let reason = [200: "OK", 202: "Accepted", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found",
                      405: "Method Not Allowed", 411: "Length Required", 413: "Content Too Large",
                      415: "Unsupported Media Type"][code] ?? "Bad Request"
        var headers = "HTTP/1.1 \(code) \(reason)\r\nConnection: close\r\nCache-Control: no-store\r\n"
        if code == 401 { headers += "WWW-Authenticate: Bearer\r\n" }
        if code == 405 { headers += "Allow: POST\r\n" }
        headers += "Content-Type: application/json\r\nContent-Length: \(data.count)\r\n\r\n"
        let response = Data(headers.utf8) + data
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.send(content: response, contentContext: .finalMessage, isComplete: true,
                            completion: .contentProcessed { error in
                if error != nil { continuation.resume(throwing: Failure.network) }
                else { continuation.resume() }
            })
        }
    }
}
