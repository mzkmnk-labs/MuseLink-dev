// Muse Gadget SDK (cc3091e), tests/test_pairing.py and link_pairing_v5.json.
// Copyright (c) Meta Platforms, Inc. and affiliates. Apache-2.0.
// Independent Swift mobile records, using only upstream vectors at runtime.
// No Bluetooth, user files, network requests, or embedded keys.
import CryptoKit
import Foundation

private typealias Step = PairingExchange.Step
private let origin = ContinuousClock.now

private func check(_ value: @autoclosure () throws -> Bool, line: Int = #line) throws {
    guard try value() else {
        print("Pairing check failed at line \(line)")
        exit(1)
    }
}

private func rejected(_ expected: PairingNotice = .invalid, _ body: () throws -> [Step]) throws {
    do { _ = try body(); try check(false) }
    catch let notice as PairingNotice { try check(notice == expected) }
}

private func json(_ command: SetupJSON) throws -> Data {
    try JSONSerialization.data(withJSONObject: command)
}

private func packet(_ step: Step) throws -> SetupJSON {
    guard case .packet(let bytes) = step,
          let value = try JSONSerialization.jsonObject(with: bytes) as? SetupJSON else { throw PairingNotice.invalid }
    return value
}

private func notice(_ steps: [Step]) -> PairingNotice? {
    guard steps.count == 1, case .notice(let value) = steps[0] else { return nil }
    return value
}

private func finish(_ steps: [Step]) -> PairingNotice? {
    guard steps.count == 2, case .finish(let value) = steps[1] else { return nil }
    return value
}

private func hex(_ text: String) -> Data {
    let bytes = Array(text.utf8)
    return Data(stride(from: 0, to: bytes.count, by: 2).map {
        UInt8(String(decoding: bytes[$0..<($0 + 2)], as: UTF8.self), radix: 16)!
    })
}

private func unpad(_ text: String) -> Data {
    let base = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    return Data(base64Encoded: base + String(repeating: "=", count: (4 - base.count % 4) % 4))!
}

private func b64(_ data: Data) -> String {
    // The SDK uses the URL-safe alphabet without padding.
    let alphabet: [Character: Character] = ["+": "-", "/": "_"]
    let raw = data.base64EncodedString().prefix { $0 != "=" }
    return String(raw.map { alphabet[$0] ?? $0 })
}

/// Use the SDK's external test keys as the phone would, independently of
/// SetupWire. Every test uses small record numbers that fit in the final byte.
private struct Mobile {
    let vector: [String: String]
    let token = "mgst_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
    let access = UUID().uuidString
    let refresh = UUID().uuidString

    init(path: String) throws {
        let bytes = try Data(contentsOf: URL(fileURLWithPath: path))
        let fixture = try JSONSerialization.jsonObject(with: bytes) as! SetupJSON
        let cases = fixture["vectors"] as! [SetupJSON]
        vector = cases.first { $0["name"] as? String == "community_app_gadget_v5" }!.compactMapValues { $0 as? String }
    }

    subscript(_ field: String) -> String { vector[field]! }

    var hello: SetupJSON {
        ["action": "pairing_client_hello", "version": 5, "pairing_auth": "none", "pairing_policy": "confirm_app",
         "mobile_pub": self["mobile_pub"], "mobile_nonce": self["mobile_nonce"]]
    }

    var finished: SetupJSON {
        ["action": "pairing_encrypted", "session_id": self["session_id"], "counter": "0",
         "tag": self["client_finished_tag"], "ciphertext": self["client_finished_ciphertext"]]
    }

    var provision: SetupJSON {
        ["action": "provision_v2", "token_type": "device", "access_token": access, "refresh_token": refresh,
         "username": "drop-me", "ssid": "drop-me", "password": "drop-me", "sdk_token": "drop-me",
         "node_id": "drop-me", "noise_host": "hatch.metaaivm.com", "api_url_v2": "https://api.muse.ai",
         "preferred_vm_id": "preferred", "extra": "drop-me"]
    }

    func seal(_ command: SetupJSON, _ count: UInt8) throws -> Data {
        let key = SymmetricKey(data: hex(self["mobile_tx_key_hex"]))
        let nonce = try AES.GCM.Nonce(data: Data(repeating: 0, count: 11) + Data([count]))
        let session = self["session_id"]
        let aad = Data("hatch-link ble setup v1|\(session)|m2d|\(count)".utf8)
        let box = try AES.GCM.seal(json(command), using: key, nonce: nonce, authenticating: aad)
        return try json(["action": "pairing_encrypted", "counter": String(count), "session_id": session,
                         "ciphertext": b64(box.ciphertext), "tag": b64(box.tag)])
    }

    func open(_ step: Step, _ count: UInt8) throws -> SetupJSON {
        let envelope = try packet(step)
        let session = self["session_id"]
        try check(envelope["type"] as? String == "pairing_encrypted")
        try check(envelope["session_id"] as? String == session)
        try check(envelope["counter"] as? String == String(count))
        let nonce = try AES.GCM.Nonce(data: Data([1]) + Data(repeating: 0, count: 10) + Data([count]))
        let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: unpad(envelope["ciphertext"] as! String),
                                        tag: unpad(envelope["tag"] as! String))
        let aad = Data("hatch-link ble setup v1|\(session)|d2m|\(count)".utf8)
        let bytes = try AES.GCM.open(box, using: SymmetricKey(data: hex(self["mobile_rx_key_hex"])), authenticating: aad)
        return try JSONSerialization.jsonObject(with: bytes) as! SetupJSON
    }

    func session() -> PairingExchange {
        let identity = SetupIdentity(mac: self["mac"])
        return PairingExchange(identity: identity, sdkToken: token, now: origin) { hello, device in
            let key = try P256.KeyAgreement.PrivateKey(rawRepresentation: hex(self["device_private_scalar_hex"]))
            return try SetupWire(hello: hello, identity: device, key: key, nonce: unpad(self["device_nonce"]))
        }
    }

    func started() throws -> PairingExchange {
        let exchange = session()
        let setup = try exchange.receive(json(hello), now: origin)
        let ready = try packet(setup[0])
        try check(ready["type"] as? String == "pairing_ready")
        for field in ["device_pub", "device_nonce", "node_id", "device_id", "session_id", "transcript_hash"] {
            try check(ready[field] as? String == self[field])
        }
        try check(ready["sdk_token"] == nil)
        return exchange
    }

    func pending() throws -> PairingExchange {
        let exchange = try started()
        let reply = try exchange.receive(json(finished), now: origin)
        try check(notice(reply) == .prompt)
        return exchange
    }

    func confirmed() throws -> PairingExchange {
        let exchange = try pending()
        let reply = try exchange.approve(now: origin)
        try check(reply.count == 1)
        try check(open(reply[0], 0)["sdk_token"] as? String == token)
        return exchange
    }

    func verifying() throws -> PairingExchange {
        let exchange = try confirmed()
        let response = try exchange.receive(seal(provision, 1), now: origin)
        try check(response.count == 3)
        return exchange
    }

    func roundTrip() throws {
        let info = try packet(session().receive(json(["action": "get_device_info"]))[0])
        try check(info["node_id"] as? String == self["node_id"] && info["pairing_protocol"] as? Int == 5)
        try check(info["sdk_token"] == nil && info["network_ready"] as? Bool == true)
        let exchange = try pending()
        let scan = try seal(["action": "wifi_scan"], 1)
        try check(notice(exchange.receive(scan, now: origin)) == .scan)
        let reply = try exchange.approve(now: origin + .seconds(89))
        try check(reply.count == 3 && notice([reply[2]]) == .current)
        let confirmation = try open(reply[0], 0)
        try check(confirmation["status"] as? String == "pairing_confirmed" && confirmation["sdk_token"] as? String == token)
        let networks = try open(reply[1], 1)
        try check(networks["type"] as? String == "wifi_scan_result" && networks["sdk_token"] == nil)
        let entries = networks["networks"] as! [SetupJSON]
        try check(entries.count == 1 && entries[0]["ssid"] as? String == "Use current connection")
        try check(entries[0]["secure"] as? Bool == false && entries[0]["password"] == nil)
        let events = try exchange.receive(seal(provision, 2), now: origin + .seconds(90))
        try check(open(events[0], 2)["status"] as? String == "wifi_connecting")
        try check(open(events[1], 3)["status"] as? String == "wifi_connected")
        guard case .verify(let record) = events[2] else { throw PairingNotice.invalid }
        try check(record.access_token == access && record.refresh_token == refresh && record.sdk_token == token)
        try check(record.node_id == self["node_id"] && record.preferred_vm_id == "preferred")
        let bytes = try JSONEncoder().encode(record)
        try check(MusePairingRecord.validated(bytes) != nil && !String(decoding: bytes, as: UTF8.self).contains("drop-me"))
        let request = PairingVerifier.request(record)
        try check(request?.url?.absoluteString == "https://api.muse.ai/fetch_vms" && request?.httpMethod == "GET")
        try check(request?.value(forHTTPHeaderField: "Authorization") == "Bearer " + access)
        try check(request?.value(forHTTPHeaderField: "X-API-Version") == "1.0.0" && request?.httpBody == nil)
        var writes = 0
        let done = try exchange.verified(true, now: origin + .seconds(91)) { saved in
            try check(saved.sdk_token == token && saved.access_token == access)
            writes += 1
        }
        try check(finish(done) == .saved && writes == 1)
        try check(open(done[0], 4)["status"] as? String == "auth_ok")
        try rejected { try exchange.verified(true) { _ in writes += 1 } }
        try check(writes == 1)
        let normal = try confirmed().receive(scan)
        try check(notice([normal[0]]) == .scan && notice([normal[2]]) == .current)
        try check(open(normal[1], 1)["type"] as? String == "wifi_scan_result")
    }

    func refusals() throws {
        for (key, value) in [("version", "5"), ("pairing_policy", "confirm_press"),
                             ("pairing_auth", "fleet_ecdsa_p256_v1"), ("mobile_pub", "AA"),
                             ("mobile_nonce", self["mobile_nonce"] + "=")] {
            var bad = hello
            bad[key] = value
            try rejected { try session().receive(json(bad)) }
        }
        for (key, value) in [("session_id", "unknown"), ("counter", "1"), ("counter", "+0"),
                             ("counter", "-0"), ("counter", "18446744073709551616"),
                             ("tag", "AA"), ("ciphertext", "AAA")] {
            var bad = finished
            bad[key] = value
            let exchange = try started()
            try rejected { try exchange.receive(json(bad)) }
            try rejected { try exchange.receive(json(finished)) }
        }
        try rejected { try started().receive(seal(["action": "wifi_scan"], 0)) }
        try rejected { try started().receive(seal(["action": "pairing_client_finished", "extra": true], 0)) }
        try rejected { try pending().receive(json(finished)) }
        try rejected { try pending().receive(json(hello)) }
        try rejected { try pending().receive(seal(provision, 1)) }
        try rejected { try confirmed().receive(json(provision)) }
        try rejected { try started().approve() }
        try rejected(.timeout) { try started().receive(json(finished), now: origin + .seconds(60)) }
        let expired = try pending()
        try rejected(.timeout) { try expired.approve(now: origin + .seconds(90)) }
        try rejected { try expired.approve() }
        let disconnected = try pending()
        _ = try disconnected.receive(seal(["action": "wifi_scan"], 1))
        disconnected.close()
        try rejected { try disconnected.approve() }
        _ = try confirmed()
        for key in ["api_url", "api_url_v2", "noise_host", "access_token", "token_type"] {
            var bad = provision
            bad[key] = key == "access_token" ? "line\nbreak" : "https://example.invalid"
            let events = try confirmed().receive(seal(bad, 1))
            try check(finish(events) == .rejected)
        }
        var writes = 0
        let abandoned = try verifying()
        abandoned.close()
        try rejected { try abandoned.verified(true) { _ in writes += 1 } }
        try rejected(.timeout) {
            try verifying().verified(true, now: origin + .seconds(120)) { _ in writes += 1 }
        }
        let failure = try verifying().verified(false) { _ in writes += 1 }
        try check(finish(failure) == .rejected && writes == 0)
        try check(open(failure[0], 3)["status"] as? String == "auth_failed")
        let exists = try verifying().verified(true) { _ in throw PairingNotice.exists }
        try check(finish(exists) == .exists)
        try check(open(exists[0], 3)["status"] as? String == "error_storage")
        let body = try json(["vm_list": [["vm_ws_url": "wss://vm.example.invalid", "vm_auth_token": access]]])
        try check(PairingVerifier.accepts(body, status: 200))
        try check(!PairingVerifier.accepts(body, status: 401))
        try check(!PairingVerifier.accepts(json(["vm_list": []]), status: 200))
        try check(!PairingVerifier.accepts(Data(), status: 200))
    }
}

private func framing() throws {
    var decoder = SetupFrames()
    for maximum in [20, 160, 500] {
        for size in [1, 19, 160, 2048, 4335] {
            let bytes = Data(repeating: 32, count: size)
            let packets = try SetupFrames.split(bytes, maximum: maximum)
            try check(packets.allSatisfy { $0.count <= min(maximum, 160) })
            try check(packets.compactMap { try decoder.accept($0) } == [bytes])
        }
    }
    try check(decoder.accept(Data([1, 2])) == Data([1, 2]))
    for bad in [Data([0xfe, 1, 2]), Data([0xfe, 0, 0]), Data([0xfe])] {
        do { _ = try decoder.accept(bad); try check(false) }
        catch SetupWireError.invalid {}
    }
    try check((try? SetupFrames.split(Data(count: 4336), maximum: 20)) == nil)
    try check((try? SetupFrames.split(Data(count: 8193), maximum: 160)) == nil)
}

@main
struct PairingTests {
    static func main() throws {
        guard CommandLine.arguments.count == 2 else { exit(2) }
        let mobile = try Mobile(path: CommandLine.arguments[1])
        try framing()
        try mobile.roundTrip()
        try mobile.refusals()
        print("Muse Gadget pairing vector and offline exchange checks passed.")
    }
}
