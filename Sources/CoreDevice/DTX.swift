import Foundation

/// Control channel only. No channel creation or device-selected method dispatch.
struct DTX {
    let id: UInt32
    var conversation: UInt32 = 0
    var wantsReply = false
    var kind: UInt32 = 2
    var payload = Data()
    var argument = Data()

    func encode() throws -> Data {
        var auxiliary = Data()
        if !argument.isEmpty {
            auxiliary.put(UInt64(0x1f0))
            auxiliary.put(UInt64(12 + argument.count))
            auxiliary.put(UInt32(10))
            auxiliary.put(UInt32(2))
            auxiliary.put(UInt32(argument.count))
            auxiliary.append(argument)
        }
        let n = auxiliary.count + payload.count
        guard n <= Self.limit else { throw Failure.tooLarge }
        var packet = Data()
        packet.put(UInt32(0x1f3d5b79))
        packet.put(UInt32(32))
        packet.put(UInt16(0))
        packet.put(UInt16(1))
        packet.put(UInt32(16 + n))
        packet.put(id)
        packet.put(conversation)
        packet.put(UInt32(0))
        packet.put(UInt32(wantsReply ? 1 : 0))
        packet.put(kind | (wantsReply ? 0x1000 : 0))
        packet.put(UInt32(auxiliary.count))
        packet.put(UInt64(n))
        packet.append(auxiliary)
        packet.append(payload)
        return packet
    }

    private static let limit = 8 * 1024 * 1024

    static func read(from channel: any Wire, until deadline: ContinuousClock.Instant) throws -> DTX {
        let header = try channel.read(32, until: deadline)
        let count: UInt16 = try header.number(at: 10)
        let length = Int(try header.number(at: 12) as UInt32)
        guard try header.number(at: 0) as UInt32 == 0x1f3d5b79,
              try header.number(at: 4) as UInt32 == 32,
              try header.number(at: 8) as UInt16 == 0, count > 0, count <= 1024,
              try header.number(at: 24) as UInt32 == 0,
              (16...limit + 16).contains(length) else { throw Failure.protocolMismatch }
        let id: UInt32 = try header.number(at: 16)
        let conversation: UInt32 = try header.number(at: 20)
        let reply = try header.number(at: 28) as UInt32 != 0
        var body = Data()
        if count == 1 {
            body = try channel.read(length, until: deadline)
        } else {
            // Fragment zero advertises the aggregate length, with no body.
            for index in 1..<count {
                let part = try channel.read(32, until: deadline)
                let size = Int(try part.number(at: 12) as UInt32)
                guard part.prefix(8) == header.prefix(8),
                      try part.number(at: 8) as UInt16 == index,
                      try part.number(at: 10) as UInt16 == count,
                      part.suffix(16) == header.suffix(16), size > 0, size <= length - body.count
                else { throw Failure.protocolMismatch }
                body.append(try channel.read(size, until: deadline))
            }
        }
        let flags: UInt32 = try body.number(at: 0)
        let auxiliary = Int(try body.number(at: 4) as UInt32)
        guard body.count == length, try body.number(at: 8) as UInt64 == UInt64(length - 16),
              auxiliary <= length - 16, flags & ~0x1fff == 0 else { throw Failure.protocolMismatch }
        var argument = Data()
        if auxiliary != 0 {
            guard auxiliary >= 28, (try body.number(at: 16) as UInt32) & 0xff == 0xf0,
                  try body.number(at: 24) as UInt64 == UInt64(auxiliary - 16),
                  try body.number(at: 32) as UInt32 == 10, try body.number(at: 36) as UInt32 == 2,
                  try body.number(at: 40) as UInt32 == UInt32(auxiliary - 28)
            else { throw Failure.protocolMismatch }
            argument = body.subdata(in: 44..<(16 + auxiliary))
        }
        return DTX(id: id, conversation: conversation, wantsReply: reply, kind: flags & 0xff,
                   payload: body.subdata(in: (16 + auxiliary)..<body.count), argument: argument)
    }
}

/// Control replies and accessibility responses arrive independently. Keep a
/// single outstanding semantic read, and discard the channel after any timeout.
final class AXSession {
    private let channel: any Wire
    private var next: UInt32 = 0
    private var subscribed = false
    private var deadline: ContinuousClock.Instant = .now

    init(channel: any Wire) { self.channel = channel }

    func start(didNegotiate: () -> Void = {}) throws {
        deadline = .now + .seconds(6)
        let api = try call("deviceAPIVersion")
        guard let version = api.int, (26...32).contains(version) else { throw Failure.protocolMismatch }
        didNegotiate()
        _ = try call("clientNeedsAccessibility:", argument: NSNumber(value: true))
        subscribed = true
    }

    func end() {
        guard subscribed else { return }
        subscribed = false
        deadline = .now + .milliseconds(250)
        _ = try? send("clientNeedsAccessibility:", argument: NSNumber(value: false), reply: false)
    }

    func hit(_ point: Point) throws -> AXHandle {
        deadline = .now + .seconds(3)
        return try AXHandle(query(.hit(point)))
    }

    func tree(app: String, pid: Int32?) throws -> Tree {
        deadline = .now + .seconds(7)
        let process: Int32
        if let pid { process = pid } else { process = try AXHandle(query(.hit(.init(x: 160, y: 280)))).pid }
        let root = try AXHandle(query(.application(process)))
        guard root.pid == process, root.application else { throw Failure.foreground }
        let result = try query(.snapshot(root))
        let tree = try AXTree.decode(result, app: app, pid: process, root: root.id)
        let foreground = try AXHandle(query(.hit(.init(x: tree.width / 2, y: tree.height * 0.36))))
        guard foreground.pid == tree.pid else { throw Failure.foreground }
        return tree
    }

    func validate(_ point: Point, in tree: Tree, target: UInt64?) throws {
        let element = try hit(point)
        guard element.pid == tree.pid else { throw Failure.foreground }
        let matches = tree.nodes.filter { $0.id == element.id && $0.visible && $0.bounds?.contains(point) == true }
        guard !matches.isEmpty else { throw Failure.stale }
        if let target, !matches.contains(where: { node in
            var current: Element? = node
            while let next = current {
                if next.id == target { return true }
                current = next.parent.map { tree.nodes[$0] }
            }
            return false
        }) { throw Failure.stale }
        let state = try query(.state(element))
        guard state["27"].boolean == true, state["32"].boolean == true,
              let rect = state["21"].rect, rect.contains(point),
              matches.contains(where: { $0.bounds == rect })
        else { throw Failure.stale }
        for key in ["33", "53"] {
            if let current = state[key].string, let risk = Safety.classify(current),
               !matches.contains(where: { Safety.classify($0.searchable) == risk }) { throw Failure.stale }
        }
    }

    private func query(_ read: AXQuery) throws -> ArchiveValue {
        guard subscribed else { throw Failure.accessibility }
        return try call("processDataFromHost:", argument: Archive.pack(read), query: read)
    }

    @discardableResult
    private func send(_ selector: String, argument: Any?, reply: Bool) throws -> UInt32 {
        next &+= 1
        let message = DTX(id: next, wantsReply: reply, payload: try Archive.pack(selector),
                          argument: try argument.map(Archive.pack) ?? Data())
        try channel.write(message.encode(), until: deadline)
        return next
    }

    private func call(_ selector: String, argument: Any? = nil, query: AXQuery? = nil) throws -> ArchiveValue {
        let ticket = try send(selector, argument: argument, reply: true)
        var response: ArchiveValue?
        var acknowledged = false
        for _ in 0..<128 {
            let packet = try DTX.read(from: channel, until: deadline)
            if packet.conversation == 1 {
                guard packet.id == ticket, packet.kind == 0 || packet.kind == 3 else { throw Failure.protocolMismatch }
                if query == nil { return packet.payload.isEmpty ? .absent : try Archive.unpack(packet.payload) }
                acknowledged = true
            } else {
                guard packet.conversation == 0, packet.kind == 2,
                      let method = try Archive.unpack(packet.payload).string else { throw Failure.protocolMismatch }
                next = max(next, packet.id)
                var result = Data()
                switch method {
                case "hostAPIVersion": result = try Archive.pack(NSNumber(value: 7))
                case "_notifyOfPublishedCapabilities:": break
                case "processDataFromRemoteDevice:": break
                default: throw Failure.protocolMismatch
                }
                if packet.wantsReply {
                    let reply = DTX(id: packet.id, conversation: 1, kind: result.isEmpty ? 0 : 3, payload: result)
                    try channel.write(reply.encode(), until: deadline)
                }
                if method == "processDataFromRemoteDevice:", let query {
                    guard let bytes = try Archive.unpack(packet.argument).data else { throw Failure.protocolMismatch }
                    let answer = try Archive.unpack(bytes)
                    guard answer["$type"].string == "AXPTranslatorResponse" else { throw Failure.protocolMismatch }
                    if answer["associatedRequestType"].int != query.type { continue }
                    guard answer["error"].int == 0 else { throw Failure.accessibility }
                    if case .fields = answer["associatedTranslationObject"], let handle = query.handle, handle.pid > 0 {
                        let returned = try AXHandle(answer["associatedTranslationObject"])
                        guard handle.pid == returned.pid, handle.id == returned.id else { throw Failure.stale }
                    }
                    response = answer["resultData"]
                }
            }
            if acknowledged, let response { return response }
        }
        throw Failure.timeout
    }
}
