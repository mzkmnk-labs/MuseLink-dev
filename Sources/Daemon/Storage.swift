import CryptoKit
import Darwin
import Foundation
import Security
import Synchronization

struct Home: Sendable {
    let directory: URL
    var socketPath: String { path("control.sock") }
    func path(_ name: String) -> String { directory.appendingPathComponent(name).path }

    init(_ directory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".muselink")) throws {
        self.directory = directory
        if mkdir(directory.path, 0o700) < 0 && errno != EEXIST { throw Failure.storage }
        var state = stat()
        guard lstat(directory.path, &state) == 0, state.st_uid == getuid(), state.st_mode & S_IFMT == S_IFDIR,
              state.st_mode & 0o077 == 0 else { throw Failure.storage }
    }

    static func openFile(_ path: String, flags: Int32) throws -> Int32 {
        let fd = open(path, flags | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard fd >= 0 else {
            if errno == ENOENT { throw Failure.notFound }
            if errno == EEXIST { throw Failure.alreadyExists }
            throw Failure.storage
        }
        var state = stat()
        guard fstat(fd, &state) == 0, state.st_mode & S_IFMT == S_IFREG, state.st_uid == getuid(),
              state.st_mode & 0o077 == 0, state.st_nlink == 1
        else { close(fd); throw Failure.storage }
        return fd
    }

    static func read(_ path: String, limit: Int = 65_536) throws -> Data {
        let fd = try openFile(path, flags: O_RDONLY)
        defer { close(fd) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        let data = try file.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw Failure.storage }
        return data
    }

    static func create(_ path: String, data: Data) throws {
        let fd = try openFile(path, flags: O_CREAT | O_WRONLY | O_EXCL)
        defer { close(fd) }
        do {
            try FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: data)
            guard fsync(fd) == 0 else { throw Failure.storage }
        } catch {
            unlink(path)
            throw Failure.storage
        }
    }

    func save(_ name: String, data: Data) throws {
        let temp = path("." + UUID().uuidString)
        try Self.create(temp, data: data)
        guard rename(temp, path(name)) == 0 else { unlink(temp); throw Failure.storage }
    }

    func binding() throws -> String {
        guard let data = try? Self.read(path("phone"), limit: 64), let digest = String(data: data, encoding: .utf8),
              Data(base64Encoded: digest)?.count == 32 else { throw Failure.pairingRequired }
        return digest
    }

    func lock() throws -> FileHandle {
        let fd = try Home.openFile(path("daemon.lock"), flags: O_CREAT | O_RDWR)
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); throw Failure.busy }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
}

/// One-way cancellation. Observers register atomically with respect to
/// invalidation, including while authentication or network writes are pending.
final class Lifetime: Sendable {
    typealias Action = @Sendable () -> Void
    private struct State: Sendable {
        var failure: Failure?
        var callbacks: [UUID: Action] = [:]
    }
    private let state = Mutex(State())

    func check() throws {
        if let failure = state.withLock({ $0.failure }) { throw failure }
    }

    func watch(_ action: @escaping Action) throws -> UUID {
        try state.withLock { state in
            if let failure = state.failure { throw failure }
            let key = UUID()
            state.callbacks[key] = action
            return key
        }
    }

    func remove(_ key: UUID) {
        state.withLock { state in state.callbacks[key] = nil }
    }

    func end(_ failure: Failure = .cancelled) {
        let callbacks = state.withLock { state -> [Action] in
            guard state.failure == nil else { return [] }
            state.failure = failure
            let actions = Array(state.callbacks.values)
            state.callbacks.removeAll()
            return actions
        }
        for action in callbacks { action() }
    }
}

final class Credential: Sendable {
    let name: String
    let digest: Data
    let lifetime = Lifetime()

    init(name: String, digest: Data) { self.name = name; self.digest = digest }

    func matches(_ hash: Data) -> Bool {
        guard digest.count == hash.count else { return false }
        return zip(digest, hash).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}

final class Vault: Sendable {
    private let home: Home
    private let records: Mutex<[String: Credential]>

    init(home: Home) throws {
        self.home = home
        var loaded: [String: Credential] = [:]
        do {
            let data = try Home.read(home.path("credentials"))
            let hashes = try JSONDecoder().decode([String: Data].self, from: data)
            guard hashes.count <= 128 else { throw Failure.storage }
            for (name, hash) in hashes {
                guard Safety.validName(name), hash.count == 32 else { throw Failure.storage }
                loaded[name] = Credential(name: name, digest: hash)
            }
        } catch Failure.notFound {
            // A new home starts with no credentials.
        } catch { throw Failure.storage }
        records = Mutex(loaded)
    }

    var names: [String] { records.withLock { $0.keys.sorted() } }

    private func save(_ entries: [String: Credential]) throws {
        try home.save("credentials", data: JSONEncoder().encode(entries.mapValues(\.digest)))
    }

    func issue(_ name: String) throws -> String {
        guard Safety.validName(name) else { throw Failure.invalidArguments }
        var random = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, random.count, &random) == errSecSuccess else { throw Failure.storage }
        let secret = Data(random).base64EncodedString().replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "=", with: "")
        let entry = Credential(name: name, digest: Data(SHA256.hash(data: Data(secret.utf8))))
        try records.withLock { entries in
            guard entries[name] == nil else { throw Failure.alreadyExists }
            guard entries.count < 128 else { throw Failure.tooLarge }
            var next = entries
            next[name] = entry
            try save(next)
            entries = next
        }
        return secret
    }

    func named(_ name: String) throws -> Credential {
        guard let entry = records.withLock({ $0[name] }) else { throw Failure.notFound }
        return entry
    }

    func authenticate(_ secret: String) throws -> Credential {
        guard secret.utf8.count == 43 else { throw Failure.unauthorized }
        let digest = Data(SHA256.hash(data: Data(secret.utf8)))
        guard let entry = records.withLock({ $0.values.first { $0.matches(digest) } })
        else { throw Failure.unauthorized }
        try entry.lifetime.check()
        return entry
    }

    func revoke(_ name: String) throws {
        let entry = try records.withLock { entries in
            guard let entry = entries[name] else { throw Failure.notFound }
            var next = entries
            next[name] = nil
            try save(next)
            entries = next
            return entry
        }
        entry.lifetime.end(.unauthorized)
    }
}

enum AuditResult: String, Codable { case began, committed, ok, failed, stopped, pending }

/// The schema deliberately has no string-valued parameters from clients,
/// credentials, device records or accessibility objects.
final class Audit: Sendable {
    private struct Entry: Encodable {
        let time: Int
        let event: AuditKind
        let result: AuditResult
        let error: String?
    }
    private let directory: Home
    private let writer = Mutex<Void>(())
    init(_ home: Home) { directory = home }

    func log(_ event: AuditKind, _ result: AuditResult, _ reason: Failure? = nil) throws {
        let item = Entry(time: Int(Date().timeIntervalSince1970), event: event, result: result, error: reason?.rawValue)
        let bytes = try JSONEncoder().encode(item) + Data([10])
        try writer.withLock { _ in
            let path = directory.path("audit.ndjson")
            var state = stat()
            if lstat(path, &state) == 0, state.st_size > 262_144 {
                guard rename(path, directory.path("previous.ndjson")) == 0 else { throw Failure.storage }
            }
            let fd = try Home.openFile(path, flags: O_CREAT | O_APPEND | O_WRONLY)
            defer { close(fd) }
            try FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: bytes)
        }
    }
}
