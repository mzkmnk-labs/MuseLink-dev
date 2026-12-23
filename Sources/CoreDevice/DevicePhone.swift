import Dispatch
import Foundation

/// One device queue owns all blocking developer-service I/O. A new transport
/// can take over a grant, but can never inherit a previously reviewed frame.
actor DevicePhone: Phone {
    nonisolated private let queue = DispatchSerialQueue(label: "MuseLink.device")
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    typealias Broker = @Sendable (UUID, String) throws -> any DeveloperServices

    private final class Connection {
        let record: DeviceRecord
        let broker: any DeveloperServices
        let axChannel: any Wire
        let hidChannel: any Wire
        let accessibility: AXSession
        let hid: HID

        init(_ device: DeviceRecord, version: String, make: Broker) throws {
            record = device
            broker = try make(record.id, version)
            try broker.hold()
            axChannel = try broker.open(.accessibility)
            hidChannel = try broker.open(.hid)
            accessibility = AXSession(channel: axChannel)
            hid = HID(channel: hidChannel)
            try hid.start()
            try accessibility.start()
        }
    }

    private let make: Broker
    private let fingerprint: String
    private let control: DeviceControl
    private var connection: Connection?
    private var generation: UInt64 = 0
    private var pid: Int32?
    private var launched: String?

    init(fingerprint: String, control: DeviceControl = DeviceControl(),
         make: @escaping Broker = { try ServiceBroker(id: $0, version: $1) }) {
        self.make = make
        self.fingerprint = fingerprint
        self.control = control
    }

    private func connected() throws -> Connection {
        let inventory = try control.inventory()
        let device = try DeviceRecord.bound(inventory.devices, fingerprint: fingerprint)
        if let connection, connection.record.route == device.route, connection.record.id == device.id,
           connection.axChannel.connected, connection.hidChannel.connected { return connection }
        closeConnection()
        try control.unlocked(device.id)
        try control.prepare(device.id)
        let new = try Connection(device, version: inventory.version, make: make)
        generation &+= 1
        connection = new
        return new
    }

    private func closeConnection() {
        connection?.accessibility.end()
        connection = nil
    }

    func disconnect() {
        closeConnection()
        pid = nil
        launched = nil
    }

    func status() -> LinkStatus {
        do {
            let link = try connected()
            try control.unlocked(link.record.id)
            return LinkStatus(route: link.record.route, generation: generation, issue: nil)
        } catch {
            closeConnection()
            return LinkStatus(route: .offline, generation: generation, issue: Failure.safe(error))
        }
    }

    func observe(app: String, check: Check) throws -> Observation {
        guard launched == app else { throw Failure.foreground }
        do {
            try check()
            let link = try connected()
            try control.unlocked(link.record.id)
            try check()
            let tree = try link.accessibility.tree(app: app, pid: pid)
            pid = tree.pid
            try check()
            let start = ContinuousClock.now
            let png = try control.capture(link.record.id)
            try check()
            let after = try link.accessibility.tree(app: app, pid: tree.pid)
            // Do not return a screenshot across an app change, a newly opened
            // secure field, keyboard movement, or a change to the target tree.
            guard after == tree else { throw Failure.stale }
            try control.unlocked(link.record.id)
            let output = try Redaction.render(png, tree: tree)
            try check()
            return Observation(tree: tree, image: output.jpeg, sample: output.sample,
                               generation: generation, captured: start)
        } catch {
            invalidateIfNeeded(error)
            throw Failure.safe(error)
        }
    }

    func apply(_ input: Input, expected: Observation?, check: Check) throws {
        let captured = expected?.captured
        func beforeCommit() throws {
            try check()
            if let captured, ContinuousClock.now - captured >= .seconds(6) { throw Failure.stale }
        }
        do {
            try check()
            let link = try connected()
            let id = link.record.id
            if let expected {
                guard expected.generation == generation, launched == expected.tree.app, expected.tree.pid == pid
                else { throw Failure.stale }
                _ = try Safety.masks(expected.tree)
            } else if launched != nil { throw Failure.stale }
            try control.unlocked(id)
            try beforeCommit()
            switch input {
            case .launch(let app):
                guard Safety.validApp(app) else { throw Failure.appNotAllowed }
                if let tree = expected?.tree {
                    let hit = try link.accessibility.hit(.init(x: tree.width / 2, y: tree.height * 0.36))
                    guard hit.pid == tree.pid else { throw Failure.foreground }
                }
                try beforeCommit()
                do { pid = try control.launch(app, on: id) } catch { throw Failure.outcomeUnknown }
                launched = app
            case .tap(let point, let target):
                guard let tree = expected?.tree else { throw Failure.stale }
                try link.accessibility.validate(point, in: tree, target: target)
                try beforeCommit()
                try link.hid.gesture(from: point, to: point, milliseconds: 60, in: tree, check: check)
            case .swipe(let a, let b, let ms):
                guard let tree = expected?.tree else { throw Failure.stale }
                for point in [a, Point(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), b] {
                    guard try link.accessibility.hit(point).pid == tree.pid else { throw Failure.foreground }
                }
                try beforeCommit()
                try link.hid.gesture(from: a, to: b, milliseconds: ms, in: tree, check: check)
            case .replace(let text):
                guard let tree = expected?.tree else { throw Failure.stale }
                try Safety.validateText(text)
                let field = try Safety.focused(tree)
                guard let rect = field.bounds else { throw Failure.noFocus }
                try link.accessibility.validate(rect.center, in: tree, target: field.id)
                try beforeCommit()
                do {
                    try control.copyText(text, on: id)
                    try check()
                    let now = try link.accessibility.tree(app: tree.app, pid: tree.pid)
                    guard try Safety.focused(now) == field, now == tree else { throw Failure.stale }
                    try control.unlocked(id)
                    try beforeCommit()
                    try link.hid.paste(check: check) {
                        let selected = try link.accessibility.tree(app: tree.app, pid: tree.pid)
                        guard try Safety.focused(selected) == field else { throw Failure.noFocus }
                        try beforeCommit()
                    }
                } catch { throw Failure.outcomeUnknown }
            }
        } catch {
            invalidateIfNeeded(error)
            throw Failure.safe(error)
        }
    }

    private func invalidateIfNeeded(_ error: any Error) {
        switch Failure.safe(error) {
        case .timeout, .protocolMismatch, .serviceUnavailable, .transport, .disconnected, .outcomeUnknown, .hid:
            closeConnection()
        default: break
        }
    }
}
