import CryptoKit
import Darwin
import Foundation

struct DeviceRecord: Sendable {
    let id: UUID
    let route: Route
    let version: Int?
    let paired: Bool
    let developer: Bool?

    var fingerprint: String {
        Data(SHA256.hash(data: Data(id.uuidString.utf8))).base64EncodedString()
    }

    init?(_ device: JSON) {
        let fields = device["properties"]
        let hardware = fields["hardware"], link = fields["connection"], software = fields["software"]
        let oldHW = device["hardwareProperties"], oldLink = device["connectionProperties"]
        let oldSW = device["deviceProperties"]
        guard let uuid = UUID(uuidString: device["identifier"].string ?? ""),
              (hardware["platform"].string ?? oldHW["platform"].string) == "iOS",
              (hardware["deviceType"].string ?? oldHW["deviceType"].string) == "iPhone",
              (hardware["reality"].string ?? oldHW["reality"].string) != "simulated"
        else { return nil }
        id = uuid
        let transport = link["transportType"].string ?? oldLink["transportType"].string
        switch transport {
        case "wired": route = .usb
        case "localNetwork": route = .wifi
        case "sameMachine": return nil
        default: route = .offline
        }
        let os = software["osVersionNumber"]
        let osString = os["stringValue"].string ?? os.string ?? oldSW["osVersionNumber"].string
        version = osString?.split(separator: ".").first.flatMap { Int($0) }
        paired = (link["pairingState"].string ?? oldLink["pairingState"].string) == "paired"
        let mode = fields["state"]["developerModeStatus"].string
            ?? software["developerModeStatus"].string ?? oldSW["developerModeStatus"].string
        developer = mode.map { $0 == "enabled" }
    }

    static func usb(_ records: [DeviceRecord]) throws -> DeviceRecord {
        let candidates = records.filter { $0.route == .usb }
        guard candidates.count == 1, let device = candidates.first else { throw Failure.selectUSB }
        if let version = device.version, version < 27 { throw Failure.wrongVersion }
        return device
    }

    static func bound(_ records: [DeviceRecord], fingerprint: String) throws -> DeviceRecord {
        let matches = records.filter { $0.fingerprint == fingerprint }
        guard matches.count == 1, let entry = matches.first, entry.route != .offline
        else { throw Failure.disconnected }
        guard entry.paired else { throw Failure.pairingRequired }
        guard let version = entry.version, version >= 27 else { throw Failure.wrongVersion }
        guard entry.developer != false else { throw Failure.developerMode }
        return entry
    }
}

struct DeviceControl: Sendable {
    // Use the installed command directly. The xcrun wrapper can launch an
    // interactive system component installer if Xcode was recently updated.
    static let command = "/Library/Developer/PrivateFrameworks/CoreDevice.framework/Resources/bin/devicectl"

    typealias Run = @Sendable ([String], Data?, Int) throws -> JSON
    var run: Run = DeviceControl.execute

    func inventory() throws -> (version: String, devices: [DeviceRecord]) {
        let response = try run(["list", "devices"], nil, 6)
        guard let devices = response["result"]["devices"].array, let version = response["info"]["version"].string
        else { throw Failure.protocolMismatch }
        return (version, devices.compactMap(DeviceRecord.init))
    }

    func pair() throws -> DeviceRecord {
        let candidate = try DeviceRecord.usb(inventory().devices)
        if !candidate.paired {
            _ = try run(["manage", "pair", "--device", candidate.id.uuidString], nil, 90)
        }
        let current = try DeviceRecord.usb(inventory().devices)
        guard current.id == candidate.id, current.paired else { throw Failure.pairingRequired }
        if let version = current.version, version < 27 { throw Failure.wrongVersion }
        return current
    }

    func prepare(_ id: UUID) throws {
        _ = try run(["device", "info", "ddiServices", "--device", id.uuidString, "--auto-mount-ddis"], nil, 25)
    }

    func unlocked(_ id: UUID) throws {
        let result = try run(["device", "info", "lockState", "--device", id.uuidString], nil, 5)["result"]
        guard let required = result["passcodeRequired"].bool ?? result["isPasscodeRequired"].bool,
              let sinceBoot = result["unlockedSinceBoot"].bool ?? result["hasBeenUnlockedSinceBoot"].bool
        else { throw Failure.lockUnknown }
        guard !required && sinceBoot else { throw Failure.locked }
        if let returnedID = result["deviceIdentifier"].string, UUID(uuidString: returnedID) != id {
            throw Failure.disconnected
        }
    }

    func launch(_ app: String, on id: UUID) throws -> Int32? {
        guard Safety.validApp(app) else { throw Failure.appNotAllowed }
        let result = try run(["device", "process", "launch", "--device", id.uuidString, "--activate", app], nil, 10)["result"]
        let process = result["process"]["processIdentifier"].int ?? result["processIdentifier"].int
        return process.flatMap(Int32.init(exactly:))
    }

    func copyText(_ text: String, on id: UUID) throws {
        try Safety.validateText(text)
        _ = try run(["device", "pasteboard", "copy", "--device", id.uuidString], Data(text.utf8), 5)
    }

    func capture(_ id: UUID) throws -> Data {
        // devicectl requires a PNG path. Confine it to a unique owner-only
        // directory and unlink it before parsing or returning any pixels.
        let fileManager = FileManager.default
        let dir = fileManager.temporaryDirectory.appendingPathComponent("muselink-\(UUID().uuidString)", isDirectory: true)
        guard mkdir(dir.path, 0o700) == 0 else { throw Failure.capture }
        let file = dir.appendingPathComponent("display.png")
        defer { try? fileManager.removeItem(at: dir) }
        _ = try run(["device", "capture", "screenshot", "--device", id.uuidString, "--destination", file.path], nil, 6)
        guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, (1...32_000_000).contains(size)
        else { throw Failure.capture }
        return try Data(contentsOf: file, options: .uncached)
    }

    static func execute(_ args: [String], _ stdin: Data?, _ seconds: Int) throws -> JSON {
        guard FileManager.default.isExecutableFile(atPath: command) else { throw Failure.toolUnavailable }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: command)
        task.arguments = ["--timeout", String(seconds), "--json-output", "-"] + args
        let env = ProcessInfo.processInfo.environment
        task.environment = env.filter { ["PATH", "HOME", "TMPDIR", "USER", "DEVELOPER_DIR", "LANG"].contains($0.key) }
        task.standardError = FileHandle.nullDevice
        let read = Pipe(), write = Pipe()
        task.standardOutput = read
        task.standardInput = stdin == nil ? FileHandle.nullDevice : write.fileHandleForReading
        do { try task.run() } catch { throw Failure.toolUnavailable }
        let timer = DispatchWorkItem {
            if task.isRunning { kill(task.processIdentifier, SIGKILL) }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(seconds + 2), execute: timer)
        defer {
            timer.cancel()
            if task.isRunning { task.terminate() }
            task.waitUntilExit()
        }
        if let stdin {
            try write.fileHandleForReading.close()
            try write.fileHandleForWriting.write(contentsOf: stdin)
            try write.fileHandleForWriting.close()
        }
        var data = Data()
        let reader = read.fileHandleForReading
        while let chunk = try reader.read(upToCount: 65_536), !chunk.isEmpty {
            guard data.count + chunk.count <= 16_000_000 else { throw Failure.tooLarge }
            data.append(chunk)
        }
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw Failure.disconnected }
        let json = try JSON.parse(data)
        guard json["info"]["outcome"].string == "success" else { throw Failure.protocolMismatch }
        return json
    }
}
