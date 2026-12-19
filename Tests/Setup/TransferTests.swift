import Foundation

@main enum TransferTests {
    static func main() throws {
        let scratch = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let transfer = Transfer(home: scratch)
        let fs = FileManager.default
        let file = scratch.appendingPathComponent("synthetic")
        let token = "mgst_" + UUID().uuidString
        try Data((token + "\n").utf8).write(to: file)
        precondition(transfer.readToken(file) == token)
        try fs.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        precondition(transfer.readToken(file) == nil)
        try fs.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        let alias = scratch.appendingPathComponent("second-copy")
        try fs.linkItem(at: file, to: alias)
        precondition(transfer.readToken(file) == nil)
        try fs.removeItem(at: alias)
        let link = scratch.appendingPathComponent("shortcut")
        try fs.createSymbolicLink(at: link, withDestinationURL: file)
        precondition(transfer.readToken(link) == nil)
        precondition(transfer.readToken(scratch) == nil)
        precondition(Transfer.validatedToken("invalid") == nil)
        precondition(Transfer.validatedToken(token + " extra") == nil)
        let record = MusePairingRecord(node_id: "fixture", access_token: UUID().uuidString,
                                       refresh_token: UUID().uuidString, username: "discard", sdk_token: token)
        try transfer.prepare()
        var invalid = record
        invalid.noise_host = "outside.invalid"
        do { try transfer.save(invalid); fatalError("Invalid origin saved") } catch {}
        try transfer.save(record)
        let result = try Data(contentsOf: transfer.destination)
        let credentials = MusePairingRecord.validated(result)
        precondition(credentials?.sdk_token == token && credentials?.username == "")
        let attributes = try fs.attributesOfItem(atPath: transfer.destination.path)
        precondition(attributes[.posixPermissions] as? Int == 0o600)
        do { try transfer.save(record); fatalError("Replaced pairing") } catch {}
        try fs.removeItem(at: transfer.destination)
        try fs.createSymbolicLink(at: transfer.destination, withDestinationURL: file)
        do { try transfer.save(record); fatalError("Followed symlink") } catch {}
        precondition(transfer.readToken(file) == token)
        print("Registration transfer validation and private file checks passed.")
    }
}
