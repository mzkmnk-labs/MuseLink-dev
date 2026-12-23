import Foundation

/// The only permitted keyboard reports are select-all, paste and release.
/// The phone interprets them using its active hardware keyboard configuration.
final class HID {
    static let panel: UInt64 = 0x101
    static let keyboard: UInt64 = 0x200
    private let messages: RemoteMessages

    init(channel: any Wire) { messages = RemoteMessages(channel) }

    func start(didConnect: () -> Void = {}) throws {
        try messages.start()
        didConnect()
        guard let response = try messages.send(message("connectedServices", [:]), until: .now + .seconds(4), wantReply: true),
              case .list(let descriptors) = response["connectedServices"] else { throw Failure.hid }
        let ids = Set(descriptors.compactMap { descriptor in
            descriptor["_ServiceID"]?.serviceID
                ?? descriptor["_CoreDevice_codablePropertyStorage"]?["_ServiceID"]?.serviceID
        })
        guard ids.contains(Self.panel), ids.contains(Self.keyboard) else { throw Failure.hid }
    }

    static func contact(_ point: Point, width: Double, height: Double, active: Bool) throws -> Data {
        guard width.isFinite, height.isFinite, width > 0, height > 0,
              point.x >= 0, point.x < width, point.y >= 0, point.y < height else { throw Failure.mask }
        var report = Data([9, 1, 1, active ? 0xc0 : 0])
        report.put(UInt16((point.x / width * 65_535).rounded()))
        report.put(UInt16((point.y / height * 65_535).rounded()))
        report.append(Data(count: 50))
        return report
    }

    static func chord(_ usage: UInt8?) -> Data {
        var report = Data(count: 39)
        report[0] = 1
        if let usage {
            for key: UInt8 in [0xe3, usage] { report[1 + Int(key / 8)] |= 1 << (key % 8) }
        }
        return report
    }

    func gesture(from: Point, to: Point, milliseconds: Int, in tree: Tree, check: () throws -> Void) throws {
        let deadline = ContinuousClock.now + .seconds(3)
        var last = from
        func contact(_ active: Bool) throws {
            let data = try Self.contact(last, width: tree.width, height: tree.height, active: active)
            try submit(data, service: Self.panel, until: deadline)
        }
        try check()
        var down = true
        do {
            try contact(true)
            let steps = from == to ? 1 : max(2, milliseconds / 12)
            let start = ContinuousClock.now
            for index in 1...steps {
                let target = start + .milliseconds(milliseconds * index / steps)
                let interval = ContinuousClock.now.duration(to: target).components
                let wait = interval.seconds * 1_000_000 + interval.attoseconds / 1_000_000_000_000
                if wait > 0 { usleep(useconds_t(clamping: wait)) }
                try check()
                if from != to {
                    let t = Double(index) / Double(steps)
                    last = Point(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)
                    try contact(true)
                }
            }
            down = false
            try contact(false)
            try barrier(until: deadline)
        } catch {
            // A lift is cleanup, never a second attempt at the gesture.
            if down { try? contact(false) }
            throw Failure.outcomeUnknown
        }
    }

    func paste(check: () throws -> Void, afterSelection: () throws -> Void) throws {
        let release = Self.chord(nil)
        try check()
        var releasing = false
        var deadline = ContinuousClock.now + .seconds(3)
        do {
            for key: UInt8 in [0x04, 0x19] {
                if key == 0x19 { try afterSelection() }
                try check()
                deadline = ContinuousClock.now + .seconds(3)
                releasing = true
                try submit(Self.chord(key), service: Self.keyboard, until: deadline)
                usleep(32_000)
                releasing = false
                try submit(release, service: Self.keyboard, until: deadline)
                try barrier(until: deadline)
            }
        } catch {
            if releasing { try? submit(release, service: Self.keyboard, until: deadline) }
            throw Failure.outcomeUnknown
        }
    }

    private func message(_ command: String, _ arguments: [String: RemoteValue]) -> RemoteValue {
        .dictionary(["messageType": .string("Request"), "featureIdentifier": .string(ServiceBroker.hidFeature),
                     "payload": .dictionary([command: .dictionary(arguments)])])
    }

    private func submit(_ report: Data, service: UInt64, until deadline: ContinuousClock.Instant) throws {
        let value = message("send", ["_0": .bytes(report), "_1": .unsigned(service)])
        _ = try messages.send(value, until: deadline, wantReply: false)
    }

    private func barrier(until deadline: ContinuousClock.Instant) throws {
        guard case .dictionary(let payload) = try messages.send(.dictionary(["isBarrier": .flag(true)]),
                                                                   until: deadline, wantReply: true),
              payload.isEmpty else { throw Failure.hid }
    }
}
