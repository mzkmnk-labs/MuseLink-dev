// Adapted from the Muse Gadget SDK (cc3091e), pairing.py, identity.py and
// ble_framing.py. Copyright (c) Meta Platforms, Inc. and affiliates.
// Apache-2.0. Swift and CryptoKit, with one ephemeral community identity per run.
import CryptoKit
import Foundation

typealias SetupJSON = [String: Any]

enum SetupWireError: Error { case invalid }

struct SetupFrames {
    private var partial = Data()
    private var total = 0
    private var expected = 0

    // CoreBluetooth reports the available payload length, excluding ATT headers.
    static func split(_ data: Data, maximum: Int) throws -> [Data] {
        let width = min(160, maximum) - 3
        guard width > 0, data.count <= 8192 else { throw SetupWireError.invalid }
        let count = max(1, (data.count + width - 1) / width)
        guard count <= 255 else { throw SetupWireError.invalid }
        return (0..<count).map { index in
            Data([0xfe, UInt8(index), UInt8(count)]) + data.dropFirst(index * width).prefix(width)
        }
    }

    mutating func accept(_ packet: Data) throws -> Data? {
        guard packet.first == 0xfe else {
            self = Self()
            guard packet.count <= 8192 else { throw SetupWireError.invalid }
            return packet
        }
        guard packet.count >= 3 else { throw SetupWireError.invalid }
        let index = Int(packet[packet.startIndex + 1])
        let count = Int(packet[packet.startIndex + 2])
        if index == 0 { self = Self(); total = count }
        guard index == expected, count == total, index < count, partial.count + packet.count - 3 <= 8192
        else { self = Self(); throw SetupWireError.invalid }
        partial.append(packet.dropFirst(3))
        expected += 1
        guard expected == total else { return nil }
        defer { self = Self() }
        return partial
    }
}

struct SetupIdentity {
    let mac: String
    let firmware = "1.0.0"
    var node: String { "gadget-" + mac.replacingOccurrences(of: ":", with: "").suffix(6) }
    var device: String { "hatch-link:" + mac }

    static func random() -> Self {
        var bytes = (0..<6).map { _ in UInt8.random(in: .min ... .max) }
        bytes[0] = (bytes[0] & 0xfc) | 2
        return Self(mac: bytes.map { String(format: "%02x", $0) }.joined(separator: ":"))
    }

    var fields: SetupJSON {
        ["device_id": device, "node_id": node, "mac": mac, "model": "hatch_link",
         "pairing_auth": "none", "pairing_auth_epoch": 0, "pairing_policy": "confirm_app"]
    }

    var info: SetupJSON {
        var result = fields
        result["type"] = "device_info"
        result["version"] = firmware
        result["build_sha"] = ""
        result["network_ready"] = true
        result["pairing_protocol"] = 5
        return result
    }
}

private extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    init(base64URL field: Any?, limit: Int = 4096) throws {
        guard let text = field as? String, (1...limit).contains(text.utf8.count),
              text.utf8.allSatisfy({
                  (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0)
                      || $0 == 45 || $0 == 95
              }) else { throw SetupWireError.invalid }
        let padded = text.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/") + String(repeating: "=", count: (4 - text.utf8.count % 4) % 4)
        guard let bytes = Data(base64Encoded: padded) else { throw SetupWireError.invalid }
        self = bytes
    }
}

/// Community v5 provides confidentiality against passive observers, without a
/// manufacturer identity. The separate local approval is always required.
final class SetupWire {
    typealias Ephemeral = P256.KeyAgreement.PrivateKey
    private static let label = "hatch-link ble setup v1"
    private let incoming: SymmetricKey
    private let outgoing: SymmetricKey
    private let session: String
    private var received: UInt64 = 0
    private var sent: UInt64 = 0
    let ready: SetupJSON

    init(hello: SetupJSON, identity: SetupIdentity,
         key: Ephemeral = .init(),
         nonce: Data = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) })) throws {
        guard hello["version"] as? Int == 5, hello["pairing_auth"] as? String == "none",
              hello["pairing_policy"] as? String == "confirm_app" else { throw SetupWireError.invalid }
        let mobile = try Data(base64URL: hello["mobile_pub"])
        let challenge = try Data(base64URL: hello["mobile_nonce"])
        guard mobile.count == 65, mobile.first == 4, challenge.count == 16, nonce.count == 16
        else { throw SetupWireError.invalid }
        let peer = try P256.KeyAgreement.PublicKey(x963Representation: mobile)
        let publicKey = key.publicKey.x963Representation.base64URL
        let transcript = """
        hatch-link-pairing-v5
        version=5
        initiator_role=mobile
        responder_role=link
        device_id=\(identity.device)
        node_id=\(identity.node)
        mac=\(identity.mac)
        model=hatch_link
        firmware_version=\(identity.firmware)
        selected_cipher_suite=p256-hkdf-sha256-aes-gcm-v1
        pairing_auth=none
        pairing_auth_epoch=0
        pairing_policy=confirm_app
        confirm_timeout_seconds=0
        mobile_pub=\(mobile.base64URL)
        device_pub=\(publicKey)
        mobile_nonce=\(challenge.base64URL)
        device_nonce=\(nonce.base64URL)
        """
        let hash = Data(SHA256.hash(data: Data(transcript.utf8)))
        let shared = try key.sharedSecretFromKeyAgreement(with: peer)
        let salt = Data(SHA256.hash(data: challenge + nonce + hash))
        let secret = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt,
                                                   sharedInfo: Data(Self.label.utf8), outputByteCount: 32)
        incoming = HKDF<SHA256>.expand(pseudoRandomKey: secret, info: Data("mobile->device".utf8), outputByteCount: 32)
        outgoing = HKDF<SHA256>.expand(pseudoRandomKey: secret, info: Data("device->mobile".utf8), outputByteCount: 32)
        var binding = SHA256()
        binding.update(data: Data("hatch-link session id v1".utf8))
        binding.update(data: hash)
        shared.withUnsafeBytes { binding.update(bufferPointer: $0) }
        session = Data(binding.finalize().prefix(16)).base64URL

        var reply = identity.fields
        reply["type"] = "pairing_ready"
        reply["version"] = 5
        reply["firmware_version"] = identity.firmware
        reply["device_pub"] = publicKey
        reply["device_nonce"] = nonce.base64URL
        reply["transcript_hash"] = hash.base64URL
        reply["session_id"] = session
        ready = reply
    }

    private func nonce(_ direction: UInt8, _ count: UInt64) throws -> AES.GCM.Nonce {
        let bytes = withUnsafeBytes(of: count.bigEndian) { Data($0) }
        return try AES.GCM.Nonce(data: Data([direction, 0, 0, 0]) + bytes)
    }

    private func aad(_ arrow: String, _ count: UInt64) -> Data {
        Data("\(Self.label)|\(session)|\(arrow)|\(count)".utf8)
    }

    func open(_ envelope: SetupJSON) throws -> SetupJSON {
        guard received < UInt64.max, envelope["session_id"] as? String == session,
              let counter = envelope["counter"] as? String,
              counter.utf8.allSatisfy({ (48...57).contains($0) }), UInt64(counter) == received
        else { throw SetupWireError.invalid }
        let ciphertext = try Data(base64URL: envelope["ciphertext"], limit: 16_384)
        let tag = try Data(base64URL: envelope["tag"])
        guard tag.count == 16 else { throw SetupWireError.invalid }
        let box = try AES.GCM.SealedBox(nonce: nonce(0, received), ciphertext: ciphertext, tag: tag)
        let plain = try AES.GCM.open(box, using: incoming, authenticating: aad("m2d", received))
        guard let command = try JSONSerialization.jsonObject(with: plain) as? SetupJSON
        else { throw SetupWireError.invalid }
        received += 1
        return command
    }

    func seal(_ message: SetupJSON) throws -> Data {
        guard sent < UInt64.max else { throw SetupWireError.invalid }
        let bytes = try JSONSerialization.data(withJSONObject: message)
        let box = try AES.GCM.seal(bytes, using: outgoing, nonce: nonce(1, sent), authenticating: aad("d2m", sent))
        let envelope = ["type": "pairing_encrypted", "session_id": session, "counter": String(sent),
                        "ciphertext": box.ciphertext.base64URL, "tag": box.tag.base64URL]
        sent += 1
        return try JSONSerialization.data(withJSONObject: envelope)
    }
}
