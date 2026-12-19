import Darwin
import Foundation

/// Only the owner should be able to read a transfer. Create a new file with
/// private permissions, refuse symlinks and never replace a previous export.
struct Transfer {
    private let checkout: URL
    let destination: URL

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        checkout = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .standardizedFileURL.resolvingSymlinksInPath()
        destination = home.appendingPathComponent("Library/Application Support/MuseLink/muse-pairing.json")
    }

    private func external(_ url: URL) -> Bool {
        let root = checkout.path.lowercased()
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path.lowercased()
        return path != root && !path.hasPrefix(root + "/")
    }

    static func validatedToken(_ raw: String) -> String? {
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.hasPrefix("mgst_"), token.utf8.count >= 12, MusePairingRecord.credential(token)
        else { return nil }
        return token
    }

    func readToken(_ file: URL) -> String? {
        guard file.isFileURL, external(file) else { return nil }
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var stats = stat()
        guard fstat(fd, &stats) == 0, stats.st_mode & S_IFMT == S_IFREG,
              stats.st_uid == geteuid(), stats.st_mode & 0o077 == 0, stats.st_nlink == 1,
              (1...16384).contains(stats.st_size),
              let data = try? handle.read(upToCount: 16_385), data.count == stats.st_size,
              let value = String(data: data, encoding: .utf8) else { return nil }
        return Self.validatedToken(value)
    }

    func prepare() throws {
        let parent = destination.deletingLastPathComponent()
        guard external(parent) else { throw CocoaError(.fileWriteNoPermission) }
        let fs = FileManager.default
        try fs.createDirectory(at: parent, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let values = try parent.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard external(parent), values.isDirectory == true, values.isSymbolicLink == false else {
            throw CocoaError(.fileWriteNoPermission)
        }
        guard !fs.fileExists(atPath: destination.path) else { throw CocoaError(.fileWriteFileExists) }
    }

    func save(_ record: MusePairingRecord) throws {
        let encoder = JSONEncoder()
        guard let checked = MusePairingRecord.validated(try encoder.encode(record)) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let data = try encoder.encode(checked)
        try prepare()
        let fd = open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try file.write(contentsOf: data)
            try file.close()
        } catch {
            try? file.close()
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }
}
