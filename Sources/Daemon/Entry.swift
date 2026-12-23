import Darwin
import Dispatch
import Foundation
import LocalAuthentication

public enum MuseLinkCommand {
    static let help = """
    muselink pair
    muselink doctor
    muselink daemon [--http PRIVATE_IP [--port PORT] [--identity KEYCHAIN_LABEL]]
    muselink token issue NAME --out NEW_FILE
    muselink token list
    muselink token revoke NAME
    muselink start NAME --allow BUNDLE_ID[,BUNDLE_ID...] [--seconds 600]
    muselink stop
    muselink stdio [--token-file FILE]

    Only local owners can start control. Leave the iPhone unlocked and supervised.
    A LAN listener requires a Keychain TLS identity. HTTP uses POST /mcp.
    """

    public static func run() async {
        signal(SIGPIPE, SIG_IGN)
        umask(0o077)
        do {
            let args = Array(CommandLine.arguments.dropFirst())
            guard !args.isEmpty, args != ["--help"], args != ["help"] else { print(help); return }
            let env = ProcessInfo.processInfo.environment
            let home: Home
            if let location = env["MUSELINK_HOME"] {
                guard location.hasPrefix("/") else { throw Failure.storage }
                home = try Home(URL(fileURLWithPath: location, isDirectory: true))
            } else { home = try Home() }
            try await dispatch(args, home: home)
        } catch {
            let failure = Failure.safe(error)
            let help = failure == .invalidArguments ? "\n" + Self.help : ""
            try? FileHandle.standardError.write(contentsOf: Data("muselink: \(failure.rawValue)\(help)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    private static func flags(_ words: ArraySlice<String>, allowed: Set<String>) throws -> [String: String] {
        var rest = words
        var values: [String: String] = [:]
        while let name = rest.popFirst() {
            guard allowed.contains(name), values[name] == nil, let value = rest.popFirst(),
                  !value.isEmpty, !value.hasPrefix("--") else { throw Failure.invalidArguments }
            values[name] = value
        }
        return values
    }

    private static func dispatch(_ args: [String], home: Home) async throws {
        switch args[0] {
        case "daemon":
            let options = try flags(args.dropFirst(), allowed: ["--http", "--port", "--identity"])
            guard let port = UInt16(options["--port"] ?? "8765"), port > 0,
                  options.isEmpty || options["--http"] != nil else { throw Failure.invalidArguments }
            try await serve(home, address: options["--http"], port: port, identity: options["--identity"])
        case "pair" where args.count == 1:
            let record = try DeviceControl().pair()
            try home.save("phone", data: Data(record.fingerprint.utf8))
            print("Paired. Enable Developer Mode on the phone, then run muselink doctor.")
        case "doctor" where args.count == 1: try doctor(home)
        case "token": try tokens(args, home: home)
        case "start" where args.count >= 4:
            let options = try flags(args.dropFirst(2), allowed: ["--allow", "--seconds"])
            guard let raw = options["--allow"], let seconds = Int(options["--seconds"] ?? "600")
            else { throw Failure.invalidArguments }
            let apps = raw.split(separator: ",", omittingEmptySubsequences: false).map { JSON.string(String($0)) }
            _ = try LocalSocket.endpoint(home, listening: false).control([
                "op": "start", "name": .string(args[1]), "apps": .array(apps), "seconds": .integer(seconds),
            ])
            print("Session active. Stay with the phone. Use muselink stop to end control.")
        case "stop" where args.count == 1:
            _ = try LocalSocket.endpoint(home, listening: false).control(["op": "stop"])
            print("Stopped.")
        case "stdio":
            let options = try flags(args.dropFirst(), allowed: ["--token-file"])
            let secret: String
            if let file = options["--token-file"] {
                secret = String(decoding: try Home.read(file, limit: 128), as: UTF8.self).trimmingCharacters(in: .newlines)
            } else {
                guard let token = ProcessInfo.processInfo.environment["MUSELINK_TOKEN"] else { throw Failure.unauthorized }
                secret = token
            }
            let server = try LocalSocket.endpoint(home, listening: false)
            _ = try server.control(["op": "attach", "secret": .string(secret)])
            try server.relay()
        default: throw Failure.invalidArguments
        }
    }

    private static func tokens(_ args: [String], home: Home) throws {
        guard args.count >= 2 else { throw Failure.invalidArguments }
        let server = try LocalSocket.endpoint(home, listening: false)
        switch args[1] {
        case "issue" where args.count == 5 && args[3] == "--out":
            let name = args[2], path = args[4]
            let fd = try Home.openFile(path, flags: O_CREAT | O_WRONLY | O_EXCL)
            defer { close(fd) }
            var issued = false
            do {
                let reply = try server.control(["op": "issue", "name": .string(name)])
                issued = true
                guard let value = reply["secret"].string, value.utf8.count == 43 else { throw Failure.protocolMismatch }
                try FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: Data((value + "\n").utf8))
                guard fsync(fd) == 0 else { throw Failure.storage }
            } catch {
                if issued {
                    _ = try? LocalSocket.endpoint(home, listening: false).control(["op": "revoke", "name": .string(name)])
                }
                unlink(path)
                throw error
            }
            print("Token saved to the new private file.")
        case "list" where args.count == 2:
            let reply = try server.control(["op": "list"])
            for name in reply["names"].array ?? [] { if let name = name.string { print(name) } }
        case "revoke" where args.count == 3:
            _ = try server.control(["op": "revoke", "name": .string(args[2])])
            print("Revoked. Remove any saved copies.")
        default: throw Failure.invalidArguments
        }
    }

    static func doctor(_ home: Home) throws {
        let tool = DeviceControl()
        let list = try tool.inventory()
        print("CoreDevice command available (version \(list.version)).")
        let setup = Process()
        setup.executableURL = URL(fileURLWithPath: "/usr/bin/xcodebuild")
        setup.arguments = ["-checkFirstLaunchStatus"]
        setup.standardError = FileHandle.nullDevice
        setup.standardOutput = FileHandle.nullDevice
        try setup.run()
        setup.waitUntilExit()
        if setup.terminationStatus != 0 { print("Xcode components need attention. Finish setup in Xcode.") }
        let local = try? LocalSocket.endpoint(home, listening: false).control(["op": "ping"])
        print(local == nil ? "Daemon stopped." : "Daemon responding.")
        let ready = LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
        print(ready ? "Owner authentication available." : "Owner authentication unavailable.")
        print("Wired iPhones: \(list.devices.filter { $0.route == .usb }.count).")
        let phone = try DeviceRecord.bound(list.devices, fingerprint: home.binding())
        print("Selected iPhone found over \(phone.route.rawValue).")
        try tool.unlocked(phone.id)
        print("Phone unlocked. The first authorized session checks accessibility and HID.")
        if !ready { throw Failure.ownerRequired }
    }

    private static func serve(_ home: Home, address: String?, port: UInt16, identity: String?) async throws {
        let lock = try home.lock()
        defer { try? lock.close() }
        let audit = Audit(home), vault = try Vault(home: home)
        let supervisor = Supervisor(vault: vault, audit: audit, owner: LocalOwner()) {
            DevicePhone(fingerprint: try home.binding(), audit: audit)
        }
        let rpc = RPC(supervisor)
        let local = try LocalServer(home: home, vault: vault, audit: audit, supervisor: supervisor, rpc: rpc)
        defer { local.stop(); unlink(home.socketPath) }
        let http = try address.map { try HTTPServer(address: $0, port: port, identity: identity, vault: vault, rpc: rpc) }
        try http?.start()
        defer { http?.stop() }
        let (events, continuation) = AsyncStream.makeStream(of: Int32.self)
        let signals = [SIGTERM, SIGINT, SIGHUP].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { continuation.yield(number) }
            source.resume()
            return source
        }
        try audit.log(.daemon, .began)
        local.start()
        for await _ in events { break }
        for source in signals { source.cancel() }
        continuation.finish()
        await supervisor.stop()
        try audit.log(.daemon, .stopped)
    }
}
