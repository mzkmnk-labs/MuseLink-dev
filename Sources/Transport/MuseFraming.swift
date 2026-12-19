// Ported from Muse Gadget SDK linux/src/musegadget/noise/{_proto,framing,
// envelope,transport}.py and link_client.py (cc3091e).
// Copyright (c) Meta Platforms, Inc. and affiliates. Licensed under Apache-2.0.
// Swift implementation limited to the Gadget control stream, with bounded buffering.
import Foundation

private enum WireError: Error { case malformed }

/// The device uses only single-byte field keys on output. On input, skip
/// unknown protobuf fields and retain only those needed at the current layer.
private struct Proto {
    private(set) var numbers: [UInt64: UInt64] = [:]
    private(set) var bytes: [UInt64: Data] = [:]

    static func number(_ field: UInt8, _ value: UInt64) -> Data {
        Data([field << 3]) + varint(value)
    }

    static func blob(_ field: UInt8, _ bytes: Data) -> Data {
        Data([field << 3 | 2]) + varint(UInt64(bytes.count)) + bytes
    }

    private static func varint(_ value: UInt64) -> Data {
        var rest = value
        var encoded = Data()
        while rest >= 128 {
            encoded.append(UInt8(rest & 127) | 128)
            rest >>= 7
        }
        encoded.append(UInt8(rest))
        return encoded
    }

    private static func read(_ input: inout Data) throws -> UInt64 {
        var value: UInt64 = 0
        for shift in stride(from: 0, through: 63, by: 7) {
            guard let byte = input.popFirst(), shift < 63 || byte <= 1 else { throw WireError.malformed }
            value |= UInt64(byte & 127) << shift
            if byte < 128 { return value }
        }
        throw WireError.malformed
    }

    init(_ message: Data, numbers: Set<UInt64> = [], bytes: Set<UInt64>) throws {
        var input = message
        while !input.isEmpty {
            let key = try Self.read(&input)
            let field = key >> 3
            let wire = key & 7
            guard (1..<(1 << 29)).contains(field), !(19000...19999).contains(field),
                  !numbers.contains(field) || wire == 0, !bytes.contains(field) || wire == 2
            else { throw WireError.malformed }

            switch wire {
            case 0:
                let value = try Self.read(&input)
                if numbers.contains(field) { self.numbers[field] = value }
            case 1, 2, 5:
                let count = wire == 2 ? try Self.read(&input) : (wire == 1 ? 8 : 4)
                guard count <= input.count else { throw WireError.malformed }
                if bytes.contains(field) { self.bytes[field] = input.prefix(Int(count)) }
                input.removeFirst(Int(count))
            default:
                throw WireError.malformed
            }
        }
    }
}

/// Each encrypted WebSocket message contains one NoiseTransportFrame.
struct MuseFrames {
    private static let chunkSize = 65_489
    private static let maxChunks = 256

    static func split(_ request: Data) throws -> [Data] {
        let total = max(1, (request.count + chunkSize - 1) / chunkSize)
        guard total <= maxChunks else { throw WireError.malformed }
        let id = UInt64.random(in: 1...UInt64.max)
        return (0..<total).map { index in
            let payload = request.dropFirst(index * chunkSize).prefix(chunkSize)
            var frame = Proto.number(1, id)
            if index > 0 { frame += Proto.number(2, UInt64(index)) }
            frame += Proto.number(3, UInt64(total))
            frame += Proto.blob(4, payload)
            return frame
        }
    }

    private struct Assembly {
        let started: TimeInterval
        var pieces: [Data?]
        var received = 0
        var size = 0
    }
    private var pending: [UInt64: Assembly] = [:]

    mutating func accept(_ data: Data, now: TimeInterval = ProcessInfo.processInfo.systemUptime) throws -> Data? {
        let chunk = try Proto(data, numbers: [1, 2, 3], bytes: [4])
        let id = chunk.numbers[1] ?? 0
        let index = chunk.numbers[2] ?? 0
        let total = chunk.numbers[3] ?? 1
        let payload = chunk.bytes[4] ?? Data()
        guard total <= Self.maxChunks, index < total, payload.count <= Self.chunkSize
        else { throw WireError.malformed }

        pending = pending.filter { now - $0.value.started <= 60 }
        let existing = pending.removeValue(forKey: id)
        guard pending.count < 16 else { throw WireError.malformed }
        if total == 1, existing == nil { return payload }

        // Cap memory across all in-flight messages on this device.
        var assembly = existing ?? Assembly(started: now, pieces: Array(repeating: nil, count: Int(total)))
        assembly.size += payload.count
        guard assembly.pieces.count == total, assembly.pieces[Int(index)] == nil,
              pending.values.reduce(assembly.size, { $0 + $1.size }) <= 16 * 1024 * 1024
        else { throw WireError.malformed }
        assembly.pieces[Int(index)] = Data(payload)
        assembly.received += 1
        guard assembly.received == total else {
            pending[id] = assembly
            return nil
        }
        var output = Data(capacity: assembly.size)
        for case let part? in assembly.pieces { output.append(part) }
        return output
    }
}

enum MuseControlStream {
    private static let streamID: UInt64 = 1
    private static let gadgetService: UInt64 = 6

    private static func request(_ content: Data) -> Data {
        let frame = Proto.number(1, streamID) + content
        return Proto.number(1, gadgetService) + Proto.blob(2, frame)
    }

    static func opening() -> Data {
        let post = Proto.blob(1, Data("POST".utf8)) + Proto.blob(2, Data("/api/gadget/control".utf8))
        return request(Proto.blob(2, post))
    }

    static func message(_ value: [String: Any]) throws -> Data {
        let json = try JSONSerialization.data(withJSONObject: value, options: .withoutEscapingSlashes)
        guard json.count + 4 <= 256 * 1024 else { throw WireError.malformed }
        let size = withUnsafeBytes(of: UInt32(json.count).littleEndian) { Data($0) }
        return request(Proto.blob(4, Proto.blob(1, size + json)))
    }

    static func response(_ envelope: Data) throws -> (data: Data, ended: Bool)? {
        let outer = try Proto(envelope, bytes: [1])
        guard let payload = outer.bytes[1], !payload.isEmpty else { throw WireError.malformed }
        let frame = try Proto(payload, numbers: [1], bytes: [2, 3, 4, 5])
        guard frame.bytes[2] == nil, frame.bytes.count <= 1 else { throw WireError.malformed }
        guard frame.numbers[1] == streamID else { return nil }
        if frame.bytes[5] != nil { throw LinkFailure.stopped(.disconnected) }
        if let head = frame.bytes[3] {
            let response = try Proto(head, numbers: [1, 4], bytes: [3])
            let status = response.numbers[1] ?? 0
            if status == 403 { throw LinkFailure.stopped(.denied) }
            guard (200...299).contains(status) else { throw LinkFailure.stopped(.disconnected) }
            return (response.bytes[3] ?? Data(), (response.numbers[4] ?? 0) != 0)
        }
        if let chunk = frame.bytes[4] {
            let body = try Proto(chunk, numbers: [2], bytes: [1])
            return (body.bytes[1] ?? Data(), (body.numbers[2] ?? 0) != 0)
        }
        return nil
    }
}

/// Body chunks may split a length prefix, or contain several JSON objects.
/// Consume in order so an unpair always wins over a later framing error.
struct MuseMessages {
    private var buffer = Data()

    mutating func append(_ payload: Data) { buffer.append(payload) }

    mutating func next() throws -> [String: Any]? {
        while buffer.count >= 4 {
            let size = buffer.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
            guard size <= 4 * 1024 * 1024 else { throw WireError.malformed }
            guard buffer.count >= 4 + size else { break }
            let raw = buffer.dropFirst(4).prefix(size)
            buffer.removeFirst(4 + size)
            if size > 0, let message = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] {
                return message
            }
        }
        return nil
    }
}
