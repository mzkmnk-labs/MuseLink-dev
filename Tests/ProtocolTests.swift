import AppKit
import Testing
import XPC
@testable import MuseLink

final class MemoryWire: Wire {
    var connected = true
    var incoming: Data
    var written: [Data] = []
    var failuresAfter: Int?
    init(_ input: Data = Data()) { incoming = input }
    func read(_ size: Int, until deadline: ContinuousClock.Instant) throws -> Data {
        guard size >= 0, size <= incoming.count else { throw Failure.transport }
        defer { incoming.removeFirst(size) }
        return Data(incoming.prefix(size))
    }
    func write(_ data: Data, until deadline: ContinuousClock.Instant) throws {
        if let limit = failuresAfter, written.count >= limit { throw Failure.transport }
        written.append(data)
    }
}

struct ProtocolTests {
    @Test func assertionIsReadyOnlyAfterFulfillment() throws {
        func message(_ phase: String, type: String = "CoreDevice.UsageAssertionSideChannelMessage") -> xpc_object_t {
            let event = xpc_dictionary_create_empty()
            let value = xpc_dictionary_create_empty()
            xpc_dictionary_set_string(event, "mangledTypeName", type)
            xpc_dictionary_set_value(value, phase, xpc_dictionary_create_empty())
            xpc_dictionary_set_value(event, "value", value)
            return event
        }
        let assertion = ServiceBroker.Assertion()
        assertion.receive(message("accepted"))
        assertion.receive(message("request", type: "CoreDevice.ServiceEvent"))
        #expect(!assertion.active)
        #expect(throws: Failure.timeout) { try assertion.wait(until: .now()) }
        assertion.receive(message("fulfilled"))
        try assertion.wait(until: .now())
        #expect(assertion.active)
        assertion.end()
        #expect(!assertion.active)
        for phase in ["fulfilled", "rejected", "unknown"] {
            let invalid = ServiceBroker.Assertion()
            invalid.receive(message(phase))
            #expect(throws: Failure.serviceUnavailable) { try invalid.wait(until: .now()) }
            #expect(!invalid.active)
        }
    }

    @Test func scopedDevices() throws {
        let id = UUID()
        let physical: JSON = [
            "identifier": .string(id.uuidString),
            "properties": [
                "hardware": ["platform": "iOS", "deviceType": "iPhone", "reality": "physical"],
                "software": ["osVersionNumber": ["stringValue": "27.2"]],
                "state": ["developerModeStatus": "enabled"],
                "connection": ["state": "connected", "transportType": "wired", "pairingState": "paired"],
            ],
        ]
        let phone = try #require(DeviceRecord(physical))
        let paired = try DeviceRecord.usb([phone])
        let lan: JSON = [
            "identifier": .string(id.uuidString),
            "connectionProperties": ["pairingState": "paired", "transportType": "localNetwork", "tunnelState": "connected"],
            "hardwareProperties": ["platform": "iOS", "deviceType": "iPhone"],
            "deviceProperties": ["osVersionNumber": "27", "developerModeStatus": "enabled"],
        ]
        let wifi = try #require(DeviceRecord(lan))
        #expect(try DeviceRecord.bound([wifi], fingerprint: paired.fingerprint).route == .wifi)
        #expect(throws: Failure.disconnected) { try DeviceRecord.bound([wifi], fingerprint: "unknown") }
        #expect(throws: Failure.selectUSB) { try DeviceRecord.usb([phone, phone]) }
        #expect(throws: Failure.selectUSB) { try DeviceRecord.usb([wifi]) }
        #expect(DeviceRecord(["identifier": .string(id.uuidString),
                              "hardwareProperties": ["platform": "iOS", "deviceType": "iPhone", "reality": "simulated"],
                              "connectionProperties": ["transportType": "wired"]]) == nil)
    }

    @Test func lockedAndMalformed() throws {
        let id = UUID()
        let locked = DeviceControl { _, _, _ in ["result": ["passcodeRequired": true, "unlockedSinceBoot": true]] }
        #expect(throws: Failure.locked) { try locked.unlocked(id) }
        let bad = DeviceControl { _, _, _ in ["result": ["passcodeRequired": "false"]] }
        #expect(throws: Failure.lockUnknown) { try bad.unlocked(id) }
        let open = DeviceControl { _, _, _ in ["result": ["passcodeRequired": false, "unlockedSinceBoot": true]] }
        try open.unlocked(id)
    }

    @Test func archiveOnlyUsesData() throws {
        let value = try Archive.unpack(Archive.pack(AXQuery.hit(.init(x: 12, y: 14))))
        #expect(value["$type"].string == "AXPTranslatorRequest")
        #expect(value["requestType"].int == 6)
        #expect(value["translation"]["$type"].string == "AXPTranslationObject")
        #expect(value["translation"]["objectID"].number != nil)
        #expect(value["parameters"]["point"]["NS.pointval"].string == "{12, 14}")
        let box = NSValue(rect: NSRect(x: 1, y: 1, width: 20, height: 80))
        let rect = try Archive.unpack(Archive.pack([2003: box]))["2003"].rect
        #expect(rect == Box(x: 1, y: 1, width: 20, height: 80))
        let nested = try Archive.unpack(Archive.pack(AXQuery.snapshot(AXHandle())))
        #expect(nested["parameters"]["parameter"]["attributes"].array?.contains(where: { $0.int == 3002 }) == true)
        #expect(throws: Failure.protocolMismatch) { try Archive.unpack(Data("invalid".utf8)) }
    }

    @Test func framing() throws {
        let payload = try Archive.pack("hostAPIVersion")
        let argument = try Archive.pack(Data([1, 3, 5]))
        let packet = try DTX(id: 7, wantsReply: true, payload: payload, argument: argument).encode()
        let result = try DTX.read(from: MemoryWire(packet), until: .now + .seconds(1))
        #expect(result.wantsReply)
        #expect(result.id == 7)
        #expect(result.payload == payload)
        #expect(result.argument == argument)
        var broken = packet
        broken[36] = 255
        #expect(throws: Failure.protocolMismatch) {
            try DTX.read(from: MemoryWire(broken), until: .now + .seconds(1))
        }
        #expect(throws: Failure.transport) {
            try DTX.read(from: MemoryWire(packet.dropLast()), until: .now + .seconds(1))
        }
    }

    @Test func descriptorProbePreservesQueuedDataAndDetectsEOF() throws {
        var pair: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw Failure.network }
        let local = try Channel(taking: pair[0])
        let remote = try Channel(taking: pair[1])
        #expect(local.connected)
        let bytes = Data([6, 7, 8])
        try remote.write(bytes, until: .now + .seconds(1))
        #expect(local.connected)
        #expect(try local.read(3, until: .now + .seconds(1)) == bytes)
        #expect(throws: Failure.timeout) { try local.read(1, until: .now + .milliseconds(5)) }
        _ = shutdown(pair[1], SHUT_RDWR)
        #expect(!local.connected)
        withExtendedLifetime(remote) {}
    }

    @Test func fragmentedAccessibilityMessages() throws {
        let payload = try Archive.pack("deviceAPIVersion")
        let packet = try DTX(id: 88, wantsReply: true, payload: payload).encode()
        let payloadSize = packet.count - 32
        func header(_ index: UInt16, _ size: Int) -> Data {
            var data = Data(packet.prefix(8))
            data.put(index)
            data.put(UInt16(3))
            data.put(UInt32(size))
            data.append(packet[16..<32])
            return data
        }
        var parts = header(0, payloadSize)
        parts.append(header(1, 24))
        parts.append(packet[32..<56])
        parts.append(header(2, payloadSize - 24))
        parts.append(packet[56...])
        let message = try DTX.read(from: MemoryWire(parts), until: .now + .seconds(1))
        #expect(message.id == 88)
        #expect(message.payload == payload)
        parts[32 + 8] = 2
        #expect(throws: Failure.protocolMismatch) {
            try DTX.read(from: MemoryWire(parts), until: .now + .seconds(1))
        }
    }

    @Test func remoteReplyReassemblyAndSequencing() throws {
        let descriptor = RemoteValue.dictionary(["_ServiceID": .dictionary(["uint": .unsigned(257)])])
        let encoded = try RemoteMessages.packet(id: 1, flags: 0x20101, value: descriptor)
        var bytes = try RemoteMessages.frame(4, stream: 0)
        bytes.append(try RemoteMessages.frame(0, stream: 3, bytes: Data(encoded.prefix(15))))
        bytes.append(try RemoteMessages.frame(6, stream: 0, bytes: Data(count: 8)))
        bytes.append(try RemoteMessages.frame(0, stream: 3, bytes: Data(encoded.dropFirst(15))))
        bytes.append(try RemoteMessages.frame(0, stream: 3, bytes: encoded))
        let remote = RemoteMessages(MemoryWire(bytes))
        try remote.start()
        let result = try remote.send(.dictionary([:]), until: .now + .seconds(1), wantReply: true)
        #expect(result?["_ServiceID"]?.serviceID == 257)
        #expect(throws: Failure.protocolMismatch) {
            try remote.send(.dictionary([:]), until: .now + .seconds(1), wantReply: true)
        }
        #expect(throws: Failure.tooLarge) { try RemoteMessages.frame(0, stream: 1, bytes: Data(count: 16_385)) }
        let property = try descriptor.encoded()
        for count in 0..<property.count {
            #expect(throws: Failure.self) { try RemoteValue.decode(Data(property.prefix(count))) }
        }
    }

    @Test func reportBoundariesAndRelease() throws {
        let point = Point(x: 195, y: 422)
        let contact = try HID.contact(point, width: 390, height: 844, active: true)
        let release = try HID.contact(point, width: 390, height: 844, active: false)
        #expect(contact.count == 58)
        #expect(Array(contact.prefix(8)) == [9, 1, 1, 192, 0, 128, 0, 128])
        #expect(Array(release.prefix(8)) == [9, 1, 1, 0, 0, 128, 0, 128])
        #expect(try HID.contact(.init(x: 0, y: 0), width: 390, height: 844, active: true)[4] == 0)
        #expect(throws: Failure.mask) {
            try HID.contact(.init(x: 390, y: 0), width: 390, height: 844, active: true)
        }
        let key = HID.chord(0x19)
        #expect(key.count == 39 && key[4] == 2 && key[29] == 8)
        #expect(HID.chord(nil).dropFirst().allSatisfy { $0 == 0 })
    }

    @Test func versionEncoding() throws {
        let version = try ServiceBroker.versionValue("651.32")
        let components = try #require(xpc_dictionary_get_value(version, "components"))
        #expect(xpc_array_get_count(components) == 5)
        #expect(xpc_array_get_uint64(components, 0) == 651)
        #expect(xpc_dictionary_get_int64(version, "originalComponentsCount") == 2)
        #expect(throws: Failure.protocolMismatch) { try ServiceBroker.versionValue("1.invalid") }
    }
}
