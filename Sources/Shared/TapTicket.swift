import CryptoKit
import Foundation

// Only public keys leave these processes. XCTest gives its public key to the
// launched app; after approval it reads the response from that exact app's UI.
// Neither a deep link nor an arbitrary process on localhost can issue a press.
struct TapTicket {
    static let lifetime: TimeInterval = 90
    let key = Curve25519.KeyAgreement.PrivateKey()
    var encoded: String { key.publicKey.rawRepresentation.base64EncodedString() }

    struct Offer {
        let peer: Curve25519.KeyAgreement.PublicKey
        let until: TimeInterval
        init?(_ raw: String?, now: TimeInterval = Date().timeIntervalSince1970) {
            guard let raw, raw.count <= 64 else { return nil }
            let fields = raw.components(separatedBy: ".")
            guard fields.count == 3, fields[0] == "2", let start = UInt64(fields[1]),
                  (0..<TapTicket.lifetime).contains(now - TimeInterval(start)),
                  let data = Data(base64Encoded: fields[2]), data.count == 32,
                  let peer = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: data) else { return nil }
            self.peer = peer
            until = TimeInterval(start) + TapTicket.lifetime
        }
    }

    struct Response {
        let peer: Curve25519.KeyAgreement.PublicKey
        let port: UInt16
        init?(_ raw: String) {
            guard raw.hasPrefix(PilotBox.prefix), raw.count <= 64 else { return nil }
            let fields = String(raw.dropFirst(PilotBox.prefix.count)).components(separatedBy: ".")
            guard fields.count == 2, let port = UInt16(fields[0]), port >= 1024,
                  let data = Data(base64Encoded: fields[1]), data.count == 32,
                  let peer = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: data) else { return nil }
            self.peer = peer
            self.port = port
        }
    }

    func offer(now: TimeInterval = Date().timeIntervalSince1970) -> String {
        "2.\(UInt64(now)).\(encoded)"
    }
}

enum TapFault: Error { case invalid, timeout, lost, unavailable, stopped }
