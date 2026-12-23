import Foundation

/// Binary property types used by the paired developer HID service. Never
/// expose a generic dictionary sender to the command line or MCP.
enum RemoteValue {
    case dictionary([String: RemoteValue]), list([RemoteValue]), string(String), bytes(Data)
    case flag(Bool), unsigned(UInt64), signed(Int64), other

    subscript(key: String) -> RemoteValue? {
        if case .dictionary(let values) = self { return values[key] }
        return nil
    }

    var serviceID: UInt64? {
        switch self {
        case .unsigned(let v): v
        case .signed(let v) where v >= 0: UInt64(v)
        case .dictionary(let v): (v["uint"] ?? v["int"])?.serviceID
        default: nil
        }
    }

    func encoded() throws -> Data {
        var data = Data()
        data.put(UInt32(0x42133742))
        data.put(UInt32(5))
        try encode(into: &data)
        return data
    }

    private func encode(into data: inout Data) throws {
        func pad(_ data: inout Data) { while !data.count.isMultiple(of: 4) { data.append(0) } }
        func block(_ tag: UInt32, _ contents: Data) throws {
            guard contents.count <= 1_048_576 else { throw Failure.tooLarge }
            data.put(tag)
            data.put(UInt32(contents.count))
            data.append(contents)
            pad(&data)
        }
        switch self {
        case .flag(let v): data.put(UInt32(0x2000)); data.put(UInt32(v ? 1 : 0))
        case .signed(let v): data.put(UInt32(0x3000)); data.put(v)
        case .unsigned(let v): data.put(UInt32(0x4000)); data.put(v)
        case .bytes(let v): try block(0x8000, v)
        case .string(let v): try block(0x9000, Data(v.utf8) + Data([0]))
        case .dictionary(let fields):
            var body = Data()
            body.put(UInt32(fields.count))
            for key in fields.keys.sorted() {
                body.append(contentsOf: key.utf8)
                body.append(0)
                pad(&body)
                try fields[key]?.encode(into: &body)
            }
            try block(0xf000, body)
        case .list(let items):
            var body = Data()
            body.put(UInt32(items.count))
            for value in items { try value.encode(into: &body) }
            try block(0xe000, body)
        case .other: throw Failure.protocolMismatch
        }
    }

    static func decode(_ data: Data) throws -> RemoteValue {
        guard data.count <= 1_048_576, try data.number(at: 0) as UInt32 == 0x42133742,
              try data.number(at: 4) as UInt32 == 5 else { throw Failure.protocolMismatch }
        var reader = Decoder(bytes: data)
        let value = try reader.next(depth: 0)
        guard reader.offset == data.count else { throw Failure.protocolMismatch }
        return value
    }

    private struct Decoder {
        let bytes: Data
        var offset = 8

        mutating func number<T: FixedWidthInteger>() throws -> T {
            let value: T = try bytes.number(at: offset)
            offset += MemoryLayout<T>.size
            return value
        }
        mutating func block(_ n: Int) throws -> Data {
            guard n >= 0, n <= bytes.count - offset else { throw Failure.protocolMismatch }
            let piece = bytes.subdata(in: offset..<(offset + n))
            offset += (n + 3) & ~3
            guard offset <= bytes.count else { throw Failure.protocolMismatch }
            return piece
        }

        mutating func next(depth: Int) throws -> RemoteValue {
            guard depth < 24 else { throw Failure.tooLarge }
            let tag: UInt32 = try number()
            switch tag {
            case 0x1000: return .other
            case 0x2000: return .flag(try number() as UInt32 != 0)
            case 0x3000: return .signed(try number())
            case 0x4000: return .unsigned(try number())
            case 0x5000, 0x7000: _ = try block(8); return .other
            case 0xa000: _ = try block(16); return .other
            case 0x8000, 0x9000:
                let length = Int(try number() as UInt32)
                let value = try block(length)
                if tag == 0x8000 { return .bytes(value) }
                guard value.last == 0, let text = String(data: value.dropLast(), encoding: .utf8)
                else { throw Failure.protocolMismatch }
                return .string(text)
            case 0xe000, 0xf000:
                let size = Int(try number() as UInt32)
                let end = offset + size
                let n = Int(try number() as UInt32)
                guard size >= 4, end <= bytes.count, n <= 16_384 else { throw Failure.protocolMismatch }
                var fields: [String: RemoteValue] = [:]
                var items: [RemoteValue] = []
                for _ in 0..<n {
                    guard offset < end else { throw Failure.protocolMismatch }
                    if tag == 0xe000 {
                        items.append(try next(depth: depth + 1))
                    } else {
                        guard let zero = bytes[offset..<end].firstIndex(of: 0), zero - offset < 4096,
                              let key = String(data: try block(zero - offset + 1).dropLast(), encoding: .utf8),
                              fields[key] == nil else { throw Failure.protocolMismatch }
                        fields[key] = try next(depth: depth + 1)
                    }
                }
                guard offset == end else { throw Failure.protocolMismatch }
                return tag == 0xe000 ? .list(items) : .dictionary(fields)
            default: throw Failure.protocolMismatch
            }
        }
    }
}

/// A narrow HTTP/2 binding for an already connected service socket. Stream
/// one carries commands, stream three carries replies. No general HTTP client.
final class RemoteMessages {
    private let wire: any Wire
    private var outgoingID: UInt64 = 1
    private var buffers: [UInt32: Data] = [:]
    private var sawSettings = false
    init(_ wire: any Wire) { self.wire = wire }

    static func frame(_ kind: UInt8, flags: UInt8 = 0, stream: UInt32, bytes: Data = Data()) throws -> Data {
        guard bytes.count <= 16_384 else { throw Failure.tooLarge }
        var data = Data([0, UInt8(bytes.count >> 8), UInt8(truncatingIfNeeded: bytes.count), kind, flags])
        data.put(stream.bigEndian)
        data.append(bytes)
        return data
    }

    static func packet(id: UInt64, flags: UInt32, value: RemoteValue? = nil) throws -> Data {
        let payload = try value?.encoded() ?? Data()
        var result = Data()
        result.put(UInt32(0x29b00b92))
        result.put(flags)
        result.put(UInt64(payload.count))
        result.put(id)
        result.append(payload)
        return result
    }

    func start() throws {
        let deadline = ContinuousClock.now + .seconds(4)
        var initial = Data("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n".utf8)
        var settings = Data()
        settings.put(UInt16(3).bigEndian)
        settings.put(UInt32(100).bigEndian)
        settings.put(UInt16(4).bigEndian)
        settings.put(UInt32(1_048_576).bigEndian)
        initial.append(try Self.frame(4, stream: 0, bytes: settings))
        initial.append(try Self.window(0, amount: 983_041))
        for (stream, flags, value) in [(UInt32(1), UInt32(1), RemoteValue.dictionary([:])),
                                       (UInt32(3), UInt32(0x400001), nil)] {
            initial.append(try Self.frame(1, flags: 4, stream: stream))
            initial.append(try Self.frame(0, stream: stream, bytes: Self.packet(id: 0, flags: flags, value: value)))
        }
        initial.append(try Self.frame(0, stream: 1, bytes: Self.packet(id: 0, flags: 0x201)))
        try wire.write(initial, until: deadline)
        while !sawSettings { try receive(until: deadline) }
    }

    func send(_ value: RemoteValue, until deadline: ContinuousClock.Instant, wantReply: Bool) throws -> RemoteValue? {
        let id = outgoingID
        outgoingID &+= 1
        let request = try Self.packet(id: id, flags: wantReply ? 0x10101 : 0x101, value: value)
        try wire.write(Self.frame(0, stream: 1, bytes: request), until: deadline)
        guard wantReply else { return nil }
        for _ in 0..<256 {
            for stream: UInt32 in [1, 3] {
                while let buffer = buffers[stream], buffer.count >= 24 {
                    guard try buffer.number(at: 0) as UInt32 == 0x29b00b92 else { throw Failure.protocolMismatch }
                    let length: UInt64 = try buffer.number(at: 8)
                    guard length <= 1_048_576 else { throw Failure.tooLarge }
                    let end = 24 + Int(length)
                    if buffer.count < end { break }
                    let flags: UInt32 = try buffer.number(at: 4)
                    let sequence: UInt64 = try buffer.number(at: 16)
                    buffers[stream] = Data(buffer.dropFirst(end))
                    if flags & 0x20000 == 0 { continue }
                    guard sequence == id else { throw Failure.protocolMismatch }
                    if length == 0 { return .dictionary([:]) }
                    return try RemoteValue.decode(buffer.subdata(in: 24..<end))
                }
            }
            try receive(until: deadline)
        }
        throw Failure.timeout
    }

    private static func window(_ stream: UInt32, amount: Int) throws -> Data {
        var value = Data()
        value.put(UInt32(amount).bigEndian)
        return try frame(8, stream: stream, bytes: value)
    }

    private func receive(until deadline: ContinuousClock.Instant) throws {
        let header = try wire.read(9, until: deadline)
        let n = Int(header[0]) << 16 | Int(header[1]) << 8 | Int(header[2])
        let stream = UInt32(bigEndian: try header.number(at: 5))
        guard n <= 16_384 else { throw Failure.tooLarge }
        let bytes = try wire.read(n, until: deadline)
        switch header[3] {
        case 0:
            guard [1, 3].contains(stream), header[4] == 0, n > 0,
                  buffers[stream, default: Data()].count + n <= 1_048_600 else { throw Failure.protocolMismatch }
            buffers[stream, default: Data()].append(bytes)
            try wire.write(Self.window(0, amount: n) + Self.window(stream, amount: n), until: deadline)
        case 4:
            guard stream == 0, n % 6 == 0 else { throw Failure.protocolMismatch }
            if header[4] & 1 == 0 {
                try wire.write(Self.frame(4, flags: 1, stream: 0), until: deadline)
                sawSettings = true
            }
        case 6:
            guard stream == 0, n == 8 else { throw Failure.protocolMismatch }
            if header[4] & 1 == 0 {
                try wire.write(Self.frame(6, flags: 1, stream: 0, bytes: bytes), until: deadline)
            }
        case 1, 8: break
        case 3, 7: throw Failure.transport
        default: throw Failure.protocolMismatch
        }
    }
}
