import AppKit
import Foundation
import ImageIO
import Synchronization
import UniformTypeIdentifiers
@testable import MuseLink

/// Test-only, in-memory endpoints. No test configuration is linked into the CLI.
final class DevicePeer: Sendable {
    static let calculator = "com.apple.calculator"
    static let clock = "com.apple.mobiletimer"
    static let maps = "com.apple.Maps"
    static let lab = "org.example.lab"
    static let apps = [calculator, clock, maps]
    let id = UUID()

    struct State: Sendable {
        var route = Route.usb
        var locked = false
        var sessions = 0
        var channelEpoch = 0
        var assertionHeld = false
        var dropOnValidation = false
        var offlineChecks = 0
        var launches = 0
        var app = ""
        var selected = 0
        var display = ""
        var focused = false
        var clipboard = ""
        var field = ""
        var inputCount = 0
        var reportCount = 0
        var swipes = 0
        var failNextBarrier = false
        var ignorePaste = false
        var loseFocusOnSelection = false
        var extra: [Element] = []
        var pid: Int32 { Int32(100 + launches) }

        mutating func launch(_ name: String) {
            app = name
            launches += 1
            focused = false
        }

        var nodes: [Element] {
            let root = Element(id: 1, parent: nil, bounds: Box(x: 0, y: 0, width: 390, height: 844), role: "Application")
            func control(_ id: UInt64, _ label: String, _ x: Double, _ y: Double) -> Element {
                Element(id: id, parent: 0, bounds: Box(x: x, y: y, width: 76, height: 50), role: "UIButton", label: label)
            }
            switch app {
            case DevicePeer.calculator:
                return [root, Element(id: 2, parent: 0, bounds: Box(x: 40, y: 180, width: 310, height: 60),
                                      role: "UILabel", value: display),
                        control(3, "7", 40, 420), control(4, "8", 160, 420)]
            case DevicePeer.clock:
                var world = control(5, "世界時計", 28, 740)
                var watch = control(6, "Stopwatch", 190, 740)
                if selected == 5 { world.traits = 4 }
                if selected == 6 { watch.traits = 4 }
                return [root, world, watch]
            case DevicePeer.maps:
                return [root, Element(id: 7, parent: 0, bounds: Box(x: 25, y: 140, width: 340, height: 48),
                                      role: "UISearchBarTextField", label: "検索", value: field, focused: focused)]
            default: return [root] + extra
            }
        }

        func hit(_ point: Point) throws -> Element {
            guard let item = nodes.last(where: { $0.bounds?.contains(point) == true }) else { throw Failure.accessibility }
            return item
        }

        mutating func tap(_ point: Point) throws {
            inputCount += 1
            switch try hit(point).id {
            case 3: display = "7"
            case 4: display = "8"
            case 5: selected = 5
            case 6: selected = 6
            case 7: focused = true
            default: break
            }
        }
    }

    let state = Mutex(State())
    let image: Data

    init() throws {
        let context = CGContext(data: nil, width: 390, height: 844, bitsPerComponent: 8, bytesPerRow: 1560,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        context?.setFillColor(gray: 1, alpha: 1)
        context?.fill(CGRect(x: 0, y: 0, width: 390, height: 844))
        let output = NSMutableData()
        guard let picture = context?.makeImage(),
              let target = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)
        else { throw Failure.capture }
        CGImageDestinationAddImage(target, picture, nil)
        guard CGImageDestinationFinalize(target) else { throw Failure.capture }
        image = output as Data
    }

    func phone() throws -> DevicePhone {
        let control = DeviceControl(run: command)
        let fingerprint = try DeviceRecord.usb(control.inventory().devices).fingerprint
        return DevicePhone(fingerprint: fingerprint, control: control) { [self] id, _ in
            guard id == self.id else { throw Failure.disconnected }
            return Services(self)
        }
    }

    func command(_ args: [String], _ input: Data?, _ timeout: Int) throws -> JSON {
        if args == ["list", "devices"] {
            let route = state.withLock { state in
                if state.route == .offline { state.offlineChecks += 1 }
                return state.route
            }
            let entry: JSON = [
                "identifier": .string(id.uuidString),
                "properties": [
                    "hardware": ["deviceType": "iPhone", "platform": "iOS", "reality": "physical"],
                    "software": ["osVersionNumber": ["stringValue": "27.1"]],
                    "state": ["developerModeStatus": "enabled"],
                    "connection": ["pairingState": "paired", "state": "connected",
                                   "transportType": .string(route == .usb ? "wired" : "localNetwork")],
                ],
            ]
            return ["info": ["version": "651.32"], "result": ["devices": route == .offline ? [] : [entry]]]
        }
        guard let index = args.firstIndex(of: "--device"), args[index + 1] == id.uuidString,
              state.withLock({ $0.route }) != .offline else { throw Failure.disconnected }
        switch Array(args.prefix(3)) {
        case ["device", "info", "ddiServices"]: return [:]
        case ["device", "info", "lockState"]:
            return ["result": ["unlockedSinceBoot": true, "passcodeRequired": .bool(state.withLock { $0.locked })]]
        case ["device", "process", "launch"]:
            guard let app = args.last else { throw Failure.invalidArguments }
            let pid = state.withLock { $0.launch(app); return $0.pid }
            return ["result": ["process": ["processIdentifier": .integer(Int(pid))]]]
        case ["device", "capture", "screenshot"]:
            guard let path = args.last else { throw Failure.capture }
            try image.write(to: URL(fileURLWithPath: path))
            return [:]
        case ["device", "pasteboard", "copy"]:
            guard let input, let text = String(data: input, encoding: .utf8), !args.contains(text)
            else { throw Failure.pasteboard }
            state.withLock { $0.clipboard = text }
            return [:]
        default: throw Failure.invalidArguments
        }
    }

    private final class Services: DeveloperServices {
        var active: Bool { peer.state.withLock { $0.assertionHeld } }
        let peer: DevicePeer
        init(_ peer: DevicePeer) { self.peer = peer }
        func hold() throws { peer.state.withLock { $0.sessions += 1; $0.assertionHeld = true } }
        func open(_ service: ServiceBroker.Service) throws -> any Wire {
            switch service {
            case .accessibility: AXPeer(peer)
            case .hid: HIDPeer(peer)
            }
        }
    }
}

final class ObjectRecord: NSObject, NSSecureCoding {
    static var supportsSecureCoding: Bool { true }
    let identifier: UInt64
    let process: Int32
    init(_ element: Element, _ state: DevicePeer.State) { identifier = element.id; process = state.pid }
    required init?(coder: NSCoder) { nil }
    func encode(with coder: NSCoder) {
        coder.encode(process, forKey: "pid")
        coder.encode(NSNumber(value: identifier), forKey: "objectID")
        coder.encode(identifier == 1, forKey: "isApplicationElement")
        coder.encode(true, forKey: "didPopuldateAppInfo")
    }
}

final class AnswerRecord: NSObject, NSSecureCoding {
    static var supportsSecureCoding: Bool { true }
    let number: Int
    let result: Any
    init(_ type: Int, _ value: Any) { number = type; result = value }
    required init?(coder: NSCoder) { nil }
    func encode(with coder: NSCoder) {
        coder.encode(number, forKey: "associatedRequestType")
        coder.encode(0, forKey: "error")
        coder.encode(result, forKey: "resultData")
    }
    func data() -> Data {
        let encoder = NSKeyedArchiver(requiringSecureCoding: true)
        encoder.setClassName("AXPTranslationObject", for: ObjectRecord.self)
        encoder.setClassName("AXPTranslatorResponse", for: AnswerRecord.self)
        encoder.encode(self, forKey: NSKeyedArchiveRootObjectKey)
        encoder.finishEncoding()
        return encoder.encodedData
    }
}

private final class AXPeer: Wire {
    let peer: DevicePeer
    let epoch: Int
    var connected: Bool { peer.state.withLock { $0.channelEpoch == epoch } }
    let response = MemoryWire()
    init(_ peer: DevicePeer) { self.peer = peer; epoch = peer.state.withLock { $0.channelEpoch } }

    func read(_ size: Int, until deadline: ContinuousClock.Instant) throws -> Data {
        try response.read(size, until: deadline)
    }

    func write(_ data: Data, until deadline: ContinuousClock.Instant) throws {
        let packet = try DTX.read(from: MemoryWire(data), until: deadline)
        if packet.conversation == 1 { return }
        let method = try Archive.unpack(packet.payload).string
        var reply = DTX(id: packet.id, conversation: 1, kind: 0)
        switch method {
        case "deviceAPIVersion":
            response.incoming.append(try DTX(id: 41, wantsReply: true, payload: Archive.pack("hostAPIVersion")).encode())
            reply.kind = 3
            reply.payload = try Archive.pack(26)
        case "clientNeedsAccessibility:": break
        case "processDataFromHost:":
            guard let request = try Archive.unpack(packet.argument).data else { throw Failure.protocolMismatch }
            let answer = try perform(Archive.unpack(request))
            let callback = DTX(id: packet.id + 1, wantsReply: true,
                               payload: try Archive.pack("processDataFromRemoteDevice:"),
                               argument: try Archive.pack(answer.data()))
            response.incoming.append(try callback.encode())
        default: throw Failure.protocolMismatch
        }
        if packet.wantsReply { response.incoming.append(try reply.encode()) }
    }

    private func perform(_ request: ArchiveValue) throws -> AnswerRecord {
        let current = peer.state.withLock { $0 }
        let nodes = current.nodes
        let params = request["parameters"]
        switch request["requestType"].int {
        case 1:
            guard params["pid"].int == Int(current.pid) else { throw Failure.foreground }
            return AnswerRecord(1, ObjectRecord(nodes[0], current))
        case 6:
            guard let text = params["point"]["NS.pointval"].string else { throw Failure.accessibility }
            let point = NSPointFromString(text)
            let item = try current.hit(.init(x: point.x, y: point.y))
            return AnswerRecord(6, ObjectRecord(item, current))
        case 5:
            guard let id = request["translation"]["objectID"].number?.uint64Value,
                  let item = nodes.first(where: { $0.id == id }), let box = item.bounds else { throw Failure.stale }
            if current.dropOnValidation { peer.state.withLock { $0.assertionHeld = false } }
            return AnswerRecord(5, [21: NSValue(rect: box.rect), 27: item.enabled, 32: item.visible] as [Int: Any])
        case 2:
            guard request["attributeType"].int == 52,
                  params["parameter"]["attributes"].array?.contains(where: { $0.int == 3002 }) == true
            else { throw Failure.accessibility }
            func snapshot(_ index: Int) -> [String: Any] {
                let node = nodes[index]
                var fields: [Int: Any] = [
                    2001: NSAttributedString(string: node.label), 2004: NSNumber(value: node.traits),
                    2025: node.visible, 5003: node.role, 5019: node.identifier,
                ]
                if let bounds = node.bounds { fields[2003] = NSValue(rect: bounds.rect) }
                if let value = node.value { fields[2006] = value }
                if index == 0 {
                    fields[3003] = current.app
                    if let target = nodes.first(where: \.focused) {
                        fields[3002] = ["UIAccessibilitySnapshotKeyElement": ObjectRecord(target, current)]
                    }
                }
                let children = nodes.indices.filter { nodes[$0].parent == index }.map(snapshot)
                return ["UIAccessibilitySnapshotKeyAttributes": fields,
                        "UIAccessibilitySnapshotKeyElement": ObjectRecord(node, current),
                        "UIAccessibilitySnapshotKeyChildren": children,
                        "UIAccessibilitySnapshotKeyChildrenCount": NSNumber(value: children.count)]
            }
            return AnswerRecord(2, snapshot(0))
        default: throw Failure.protocolMismatch
        }
    }
}

private extension Box {
    var rect: NSRect { NSRect(x: x, y: y, width: width, height: height) }
}

private final class HIDPeer: Wire {
    let peer: DevicePeer
    let epoch: Int
    var connected: Bool { peer.state.withLock { $0.channelEpoch == epoch } }
    let response = MemoryWire()
    var pressedAt: Point?
    var selectedAll = false
    init(_ peer: DevicePeer) { self.peer = peer; epoch = peer.state.withLock { $0.channelEpoch } }

    func read(_ size: Int, until deadline: ContinuousClock.Instant) throws -> Data {
        try response.read(size, until: deadline)
    }

    func write(_ data: Data, until deadline: ContinuousClock.Instant) throws {
        if data.starts(with: "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n".utf8) {
            response.incoming.append(try RemoteMessages.frame(4, stream: 0))
            return
        }
        guard data.count >= 9, data[3] == 0 else { return }
        guard data.count >= 33, data[8] == 1, try data.number(at: 9) as UInt32 == 0x29b00b92,
              try data.number(at: 17) as UInt64 == UInt64(data.count - 33) else { throw Failure.protocolMismatch }
        let number: UInt64 = try data.number(at: 25)
        let message = try RemoteValue.decode(data.subdata(in: 33..<data.count))
        var answer: RemoteValue = .dictionary([:])
        if case .flag(true) = message["isBarrier"] {
            if peer.state.withLock({ $0.failNextBarrier }) { throw Failure.transport }
        } else if message["payload"]?["connectedServices"] != nil {
            answer = .dictionary(["connectedServices": .list([
                .dictionary(["_ServiceID": .unsigned(257)]), .dictionary(["_ServiceID": .unsigned(512)]),
            ])])
        } else if let report = message["payload"]?["send"], case .bytes(let bytes) = report["_0"] {
            try receive(bytes, target: report["_1"]?.serviceID)
            return
        } else { throw Failure.protocolMismatch }
        let packet = try RemoteMessages.packet(id: number, flags: 0x20101, value: answer)
        response.incoming.append(try RemoteMessages.frame(0, stream: 3, bytes: packet))
    }

    private func receive(_ report: Data, target: UInt64?) throws {
        peer.state.withLock { $0.reportCount += 1 }
        if target == 257, report.count == 58, report[0] == 9, report[1] == 1 {
            let p = Point(x: Double(try report.number(at: 4) as UInt16) * 390 / 65_535,
                          y: Double(try report.number(at: 6) as UInt16) * 844 / 65_535)
            if report[3] == 0xc0 {
                if pressedAt == nil { pressedAt = p }
            } else if report[3] == 0, let start = pressedAt {
                pressedAt = nil
                if hypot(p.x - start.x, p.y - start.y) < 2 {
                    try peer.state.withLock { try $0.tap(p) }
                } else { peer.state.withLock { $0.swipes += 1 } }
            } else { throw Failure.hid }
        } else if target == 512, report.count == 39, report[0] == 1 {
            guard report[29] == 8 else {
                if report.dropFirst().allSatisfy({ $0 == 0 }) { return }
                throw Failure.hid
            }
            if report[1] == 16 {
                selectedAll = true
                peer.state.withLock { if $0.loseFocusOnSelection { $0.focused = false } }
                return
            }
            guard report[4] == 2, selectedAll else { throw Failure.hid }
            selectedAll = false
            try peer.state.withLock { state in
                guard state.focused else { throw Failure.noFocus }
                state.inputCount += 1
                if !state.ignorePaste { state.field = state.clipboard }
            }
        } else { throw Failure.hid }
    }
}
