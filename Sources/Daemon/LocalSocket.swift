import Darwin
import Dispatch
import Foundation
import Synchronization

/// Owner operations and stdio attachment use a private, same-UID Unix socket.
/// A connection is permanently classified by its first record.
final class LocalSocket: Sendable {
    private let fd: Int32
    private let writeLock = Mutex<Void>(())
    let lifetime = Lifetime()
    let nativeEnd: @Sendable () -> Void

    private init(_ descriptor: Int32) {
        fd = descriptor
        nativeEnd = { _ = shutdown(descriptor, SHUT_RDWR) }
        var on: Int32 = 1
        var timeout = timeval(tv_sec: 10, tv_usec: 0)
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout.size(ofValue: on)))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout)))
    }

    deinit { close(fd) }

    func end() {
        lifetime.end()
        nativeEnd()
    }

    static func endpoint(_ home: Home, listening: Bool) throws -> LocalSocket {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let count = MemoryLayout.size(ofValue: address.sun_path)
        let path = home.socketPath
        guard path.utf8.count < count else { throw Failure.storage }
        _ = withUnsafeMutableBytes(of: &address.sun_path) { destination in
            path.withCString { source in memcpy(destination.baseAddress, source, path.utf8.count + 1) }
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure.network }
        let result = LocalSocket(fd)
        if listening {
            var info = stat()
            if lstat(path, &info) == 0 {
                guard info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFSOCK, unlink(path) == 0
                else { throw Failure.storage }
            }
        }
        let length = socklen_t(address.sun_len)
        let status = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                if listening { return bind(fd, sa, length) }
                return connect(fd, sa, length)
            }
        }
        guard status == 0 else { throw Failure.daemonUnavailable }
        if listening {
            guard chmod(path, 0o600) == 0 && listen(fd, 24) == 0 else { throw Failure.network }
        } else { try result.authenticatePeer() }
        return result
    }

    private func authenticatePeer() throws {
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else { throw Failure.unauthorized }
    }

    func take() throws -> LocalSocket {
        let peer = accept(fd, nil, nil)
        guard peer >= 0 else { throw Failure.network }
        let client = LocalSocket(peer)
        try client.authenticatePeer()
        return client
    }

    func write(_ bytes: Data) throws {
        try writeLock.withLock { _ in
            try lifetime.check()
            try bytes.withUnsafeBytes { source in
                guard let base = source.baseAddress else { return }
                var sent = 0
                while sent < source.count {
                    let n = send(fd, base.advanced(by: sent), source.count - sent, 0)
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else { throw Failure.network }
                    sent += n
                }
            }
        }
    }

    func sendLine(_ value: JSON) throws { try write(value.data() + Data([10])) }

    func receive(timeout: Int32 = -1) throws -> Data {
        var item = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        var result: Int32
        repeat { result = poll(&item, 1, timeout) } while result < 0 && errno == EINTR
        guard result > 0 else { throw result == 0 ? Failure.timeout : Failure.network }
        var bytes = [UInt8](repeating: 0, count: 16_384)
        let n = recv(fd, &bytes, bytes.count, 0)
        guard n > 0 else { throw Failure.network }
        return Data(bytes.prefix(n))
    }

    func hello() throws -> JSON {
        var data = Data()
        let end = ContinuousClock.now + .seconds(90)
        while data.count <= 8192, ContinuousClock.now < end {
            data.append(try receive(timeout: 90_000))
            if data.last == 10 { return try JSON.parse(data) }
        }
        throw Failure.invalidRequest
    }

    func control(_ request: JSON) throws -> JSON {
        try sendLine(request)
        let answer = try hello()
        if let error = answer["error"].string { throw Failure(rawValue: error) ?? Failure.unavailable }
        guard answer["ok"] == true else { throw Failure.protocolMismatch }
        return answer
    }
}

final class LocalServer: Sendable {
    private let listener: LocalSocket
    private let vault: Vault
    private let audit: Audit
    private let supervisor: Supervisor
    private let rpc: RPC
    private let sessions = Mutex<[UUID: LocalSocket]>([:])

    init(home: Home, vault: Vault, audit: Audit, supervisor: Supervisor, rpc: RPC) throws {
        listener = try .endpoint(home, listening: true)
        self.vault = vault
        self.audit = audit
        self.supervisor = supervisor
        self.rpc = rpc
    }

    func start() {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            while (try? listener.lifetime.check()) != nil {
                do {
                    let peer = try listener.take()
                    let key = UUID()
                    let admitted = sessions.withLock { sessions in
                        if sessions.count >= 24 { return false }
                        sessions[key] = peer
                        return true
                    }
                    guard admitted else { peer.end(); continue }
                    DispatchQueue.global(qos: .userInitiated).async { [self] in
                        defer { sessions.withLock { $0[key] = nil }; peer.end() }
                        handle(peer)
                    }
                } catch { usleep(20_000) }
            }
        }
    }

    func stop() {
        listener.end()
        let clients = sessions.withLock { Array($0.values) }
        for peer in clients { peer.end() }
    }

    private func handle(_ peer: LocalSocket) {
        do {
            let hello = try peer.hello()
            if hello["op"] == "attach" {
                let token = try vault.authenticate(hello["secret"].string ?? "")
                let watch = try token.lifetime.watch { peer.end() }
                defer { token.lifetime.remove(watch) }
                try peer.sendLine(["ok": true])
                try stream(peer, token: token)
            } else {
                let command = Task {
                    defer { peer.end() }
                    do { try await peer.sendLine(admin(hello, client: peer.lifetime)) }
                    catch { try? peer.sendLine(["error": .string(Failure.safe(error).rawValue)]) }
                }
                // A disconnected owner cannot leave a session-start prompt alive.
                _ = try? peer.receive(timeout: 90_000)
                command.cancel()
            }
        } catch {
            try? peer.sendLine(["error": .string(Failure.safe(error).rawValue)])
        }
    }

    private func admin(_ hello: JSON, client: Lifetime) async throws -> JSON {
        let name = hello["name"].string ?? ""
        switch hello["op"].string {
        case "issue":
            try audit.log(.issue, .began)
            return ["ok": true, "secret": .string(try vault.issue(name))]
        case "revoke": try await supervisor.revoke(name)
        case "list": return ["ok": true, "names": .array(vault.names.map(JSON.string))]
        case "start":
            guard let ids = hello["apps"].array, let seconds = hello["seconds"].int,
                  ids.allSatisfy({ $0.string != nil }) else { throw Failure.invalidArguments }
            try await supervisor.start(name: name, apps: ids.compactMap(\.string), seconds: seconds, client: client)
        case "stop": await supervisor.stop()
        case "ping": break
        default: throw Failure.invalidArguments
        }
        return ["ok": true]
    }

    private func stream(_ peer: LocalSocket, token: Credential) throws {
        var buffer = Data()
        let slots = DispatchSemaphore(value: 12)
        while true {
            buffer.append(try peer.receive())
            while let pos = buffer.firstIndex(of: 10) {
                let line = Data(buffer[..<pos])
                buffer.removeSubrange(...pos)
                guard line.count <= 65_536 else { throw Failure.tooLarge }
                guard let message = try? JSON.parse(line) else {
                    try peer.sendLine(RPC.error(.null, -32700, "Parse error"))
                    continue
                }
                guard slots.wait(timeout: .now()) == .success else { throw Failure.busy }
                Task {
                    defer { slots.signal() }
                    do {
                        if let reply = try await rpc.handle(message, credential: token, client: peer.lifetime) {
                            let bytes = try reply.data() + Data([10])
                            try token.lifetime.check()
                            try peer.write(bytes)
                        }
                    } catch { peer.end() }
                }
            }
            guard buffer.count <= 65_536 else { throw Failure.tooLarge }
        }
    }
}

extension LocalSocket {
    /// Byte-for-byte stdio after local authentication. Watch the peer even
    /// while stdin is idle so a revoked token tears down the subprocess.
    func relay() throws {
        var input = Data(), waiting = 0
        var eof = false
        var bytes = [UInt8](repeating: 0, count: 16_384)
        while !eof || waiting > 0 {
            var items = [
                pollfd(fd: fd, events: Int16(POLLIN), revents: 0),
                pollfd(fd: eof ? -1 : STDIN_FILENO, events: Int16(POLLIN), revents: 0),
            ]
            let ready = poll(&items, 2, -1)
            if ready < 0 && errno == EINTR { continue }
            guard ready > 0 else { throw Failure.network }
            if items[0].revents != 0 {
                let n = recv(fd, &bytes, bytes.count, 0)
                if n == 0 { return }
                guard n > 0 else { throw Failure.network }
                let chunk = Data(bytes.prefix(n))
                waiting = max(0, waiting - chunk.count(where: { $0 == 10 }))
                try FileHandle.standardOutput.write(contentsOf: chunk)
            }
            if items[1].revents != 0 {
                let n = Darwin.read(STDIN_FILENO, &bytes, bytes.count)
                if n < 0 && errno == EINTR { continue }
                guard n >= 0 else { throw Failure.network }
                if n == 0 { eof = true; continue }
                input.append(contentsOf: bytes.prefix(n))
                while let pos = input.firstIndex(of: 10) {
                    let line = Data(input[..<pos])
                    input.removeSubrange(...pos)
                    guard line.count <= 65_536 else { throw Failure.tooLarge }
                    let message = try? JSON.parse(line)
                    if message?["method"].string == nil || message?.object?["id"] != nil { waiting += 1 }
                    try write(line + Data([10]))
                }
                guard input.count <= 65_536 else { throw Failure.tooLarge }
            }
        }
    }
}
