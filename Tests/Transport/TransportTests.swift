// Synthetic control envelopes generated with Muse Gadget SDK noise/envelope.py
// (cc3091e), Copyright (c) Meta Platforms, Inc. and affiliates, Apache-2.0.
// Standalone Swift tests for the device subset. No service or account required.
import Foundation

@main
enum TransportTests {
    static func main() throws {
        try lifecycle()
        try framing()
        try envelopes()
        try messages()
        print("Verified channel lifecycle, transport chunks, control envelopes and JSON framing")
    }

    private static func check(_ pass: Bool, line: UInt = #line) {
        precondition(pass, "Transport check failed", line: line)
    }

    private static func fails<T>(_ operation: @autoclosure () throws -> T,
                                 with mark: Mark? = nil, line: UInt = #line) {
        do {
            _ = try operation()
            preconditionFailure("Expected a transport error", line: line)
        } catch {
            if let mark { check((error as? LinkFailure) == .stopped(mark), line: line) }
        }
    }

    private static func lifecycle() throws {
        let channel = MuseChannel(roaming: false)
        let hello = try channel.begin()
        check(hello.count == 32)
        check(try MuseChannel(roaming: false).begin() != hello)
        fails(try channel.authenticate(Data()), with: .invalidHandshake)
        fails(try channel.begin(), with: .handshakeFailed)
        fails(try channel.register(node: "test"), with: .rejected)
        fails(try channel.receive(Data()), with: .disconnected)
        fails(try channel.reportPilot(.refused, for: "test"), with: .disconnected)
    }

    private static func framing() throws {
        for length in [0, 1, 65_489, 65_490, 135_000] {
            let payload = Data((0..<length).map { UInt8(truncatingIfNeeded: $0) })
            let pieces = try MuseFrames.split(payload)
            check(pieces.count == max(1, (length + 65_488) / 65_489))
            var frames = MuseFrames()
            for i in pieces.indices.reversed() {
                let result = try frames.accept(pieces[i])
                check(result == (i == 0 ? payload : nil))
            }
        }
        // A single assembly can span other complete envelopes, but never a duplicate.
        var frames = MuseFrames()
        let first = Data([8, 1, 24, 2, 34, 1, 65])
        let second = Data([8, 1, 16, 1, 24, 2, 34, 1, 66])
        check(try frames.accept(first, now: 0) == nil)
        check(try frames.accept(second, now: 61) == nil)
        check(try frames.accept(Data([8, 2, 34, 1, 88, 45, 0, 0, 0, 0]), now: 62) == Data([88]))
        check(try frames.accept(first, now: 63) == Data([65, 66]))
        check(try frames.accept(first) == nil)
        fails(try frames.accept(first))
        let malformed: [[UInt8]] = [
            [0], [8, 128], [24, 0], [16, 1, 24, 1], [24, 129, 2],
            [34, 2, 1], [34] + Array(repeating: 255, count: 10), [32, 0],
            [8] + Array(repeating: 128, count: 9) + [2]
        ]
        for bad in malformed {
            var decoder = MuseFrames()
            fails(try decoder.accept(Data(bad)))
        }
    }

    private static func envelopes() throws {
        let header = try MuseControlStream.response(Data([10, 11, 8, 1, 26, 7, 8, 200, 1, 26, 2, 88, 89]))
        check(header?.data == Data("XY".utf8) && header?.ended == false)
        let last = try MuseControlStream.response(Data([10, 11, 8, 1, 34, 7, 10, 3, 97, 98, 99, 16, 1]))
        check(last?.data == Data("abc".utf8) && last?.ended == true)
        check(try MuseControlStream.response(Data([10, 9, 8, 7, 34, 5, 10, 3, 49, 50, 51])) == nil)
        fails(try MuseControlStream.response(Data([10, 7, 8, 1, 26, 3, 8, 147, 3])), with: .denied)
        fails(try MuseControlStream.response(Data([10, 4, 8, 1, 42, 0])), with: .disconnected)
        fails(try MuseControlStream.response(Data([10, 0])))
    }

    private static func messages() throws {
        var reader = MuseMessages()
        let message = Data([7, 0, 0, 0]) + Data(#"{"a":1}"#.utf8)
        reader.append(Data([0, 0, 0, 0, 1, 0, 0, 0, 255]) + message.prefix(3))
        check(try reader.next() == nil)
        reader.append(message.dropFirst(3) + message + Data([1, 0, 64, 0]))
        check(try reader.next()?["a"] as? Int == 1)
        check(try reader.next()?["a"] as? Int == 1)
        fails(try reader.next())

        // A full image of slash-heavy base64 still fits the VM control budget.
        let jpeg = Data(repeating: 255, count: 120 * 1024)
        let encoded = try MuseControlStream.message(["data_base64": jpeg.base64EncodedString()])
        check(try MuseFrames.split(encoded).count == 3)
        fails(try MuseControlStream.message(["oversize": String(repeating: "a", count: 256 * 1024)]))
    }
}
