import Foundation

/// The SDK peer sees opaque synthetic bytes. This fixture cannot access a UI.
private struct Fixture {
    let roaming: Bool
    private var grant = PilotGrant()
    private var app: String?
    private var editable = false

    init(roaming: Bool) {
        self.roaming = roaming
    }

    var closed: Bool { grant.closed }

    mutating func respond(_ command: PilotCommand) -> PilotReply {
        let now = ProcessInfo.processInfo.systemUptime
        guard grant.accepts(command, now: now) else { return .refused }
        var changed: Bool?
        switch command {
        case .ownerRequired, .path, .element: return .refused
        case .finish:
            grant.stop()
            return .finished
        case .open(let key, let id):
            guard roaming, grant.switchApp(key, to: id, now: now) else { return .refused }
            app = id
            editable = false
        case .act(let key, let motion):
            if case .type = motion, !editable { return .refused }
            guard grant.spend(key, motion, now: now) else { return .refused }
            if case .tap = motion { editable = roaming } else { editable = false }
            changed = true
        case .screen:
            if roaming && app == nil { return .chooseApp }
            editable = false
        }
        guard let key = grant.observe(now: now) else { return .refused }
        // Large enough to exercise segmentation. No real pixels are transferred.
        let bytes = Data(repeating: UInt8(truncatingIfNeeded: grant.frames), count: 118_000)
        let jpeg = Data([255, 216]) + bytes + Data([255, 217])
        return .image(PilotObservation(frame: key, jpeg: jpeg, words: [], remaining: nil,
                                       changed: changed, app: app, canType: roaming ? editable : nil))
    }
}

@main
struct Interop {
    static func main() throws {
        func emit(_ data: Data) {
            FileHandle.standardOutput.write(Data((data.base64EncodedString() + "\n").utf8))
        }
        let roaming = CommandLine.arguments.contains("--roaming")
        var fixture = Fixture(roaming: roaming)
        let channel = MuseChannel(roaming: roaming)
        emit(try channel.begin())
        guard let line = readLine(), let second = Data(base64Encoded: line) else { exit(2) }
        emit(try channel.authenticate(second))
        for frame in try channel.register(node: "test-node") { emit(frame) }
        while let input = readLine(), let frame = Data(base64Encoded: input) {
            let delivery = try channel.receive(frame)
            for packet in delivery.packets { emit(packet) }
            for (id, command) in delivery.pilotSteps {
                let output = fixture.respond(command)
                for packet in try channel.reportPilot(output, for: id) { emit(packet) }
            }
            FileHandle.standardOutput.write(Data("done\n".utf8))
        }
        guard fixture.closed else { exit(3) }
    }
}
