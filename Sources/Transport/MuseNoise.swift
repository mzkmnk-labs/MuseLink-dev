// Swift port of Muse Gadget SDK linux/src/musegadget/noise/noise_xx.py (cc3091e).
// Copyright (c) Meta Platforms, Inc. and affiliates. Licensed under Apache-2.0.
// Adapted to CryptoKit and the initiator side of a single device connection.
import CryptoKit
import Foundation

private enum NoiseError: Error { case invalid }

/// Keep the counter and key together, even if their owner changes state.
/// A failed operation retires the whole channel.
private final class Direction {
    private let key: SymmetricKey
    private var counter: UInt64 = 0

    init(_ key: SymmetricKey) { self.key = key }

    private func nonce() throws -> AES.GCM.Nonce {
        guard counter < (1 << 53) - 1 else { throw NoiseError.invalid }
        var bytes = Data(repeating: 0, count: 4)
        withUnsafeBytes(of: counter.bigEndian) { bytes.append(contentsOf: $0) }
        counter += 1
        return try AES.GCM.Nonce(data: bytes)
    }

    func seal(_ data: Data, authenticating hash: Data) throws -> Data {
        let box = try AES.GCM.seal(data, using: key, nonce: nonce(), authenticating: hash)
        return box.ciphertext + box.tag
    }

    func open(_ data: Data, authenticating hash: Data) throws -> Data {
        guard data.count >= 16 else { throw NoiseError.invalid }
        let box = try AES.GCM.SealedBox(nonce: nonce(), ciphertext: data.dropLast(16), tag: data.suffix(16))
        return try AES.GCM.open(box, using: key, authenticating: hash)
    }
}

struct MuseTransport {
    private let outgoing: Direction
    private let incoming: Direction

    fileprivate init(split: SymmetricKey) {
        outgoing = Direction(split.withUnsafeBytes { SymmetricKey(data: $0.prefix(32)) })
        incoming = Direction(split.withUnsafeBytes { SymmetricKey(data: $0.suffix(32)) })
    }

    func seal(_ frame: Data) throws -> Data { try outgoing.seal(frame, authenticating: Data()) }
    func open(_ frame: Data) throws -> Data { try incoming.open(frame, authenticating: Data()) }
}

private typealias Agreement = Curve25519.KeyAgreement

private struct Transcript {
    private var chain: Data
    private(set) var hash: Data

    init() {
        var name = Data("Noise_XX_25519_AESGCM_SHA256".utf8)
        name.append(Data(repeating: 0, count: 32 - name.count))
        chain = name
        hash = Data(SHA256.hash(data: name)) // Empty prologue.
    }

    mutating func mix(_ bytes: Data) {
        hash = Data(SHA256.hash(data: hash + bytes))
    }

    mutating func agree(_ local: Agreement.PrivateKey, _ remote: Data) throws -> Direction {
        let peer = try Agreement.PublicKey(rawRepresentation: remote)
        let secret = try local.sharedSecretFromKeyAgreement(with: peer)
        guard !(secret == Data(repeating: 0, count: 32)) else { throw NoiseError.invalid }
        let output = secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: chain,
                                                   sharedInfo: Data(), outputByteCount: 64)
        chain = output.withUnsafeBytes { Data($0.prefix(32)) }
        return Direction(output.withUnsafeBytes { SymmetricKey(data: $0.suffix(32)) })
    }

    func split() -> MuseTransport {
        let output = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data()),
                                            salt: chain, outputByteCount: 64)
        return MuseTransport(split: output)
    }
}

struct MuseHandshake {
    private let ephemeral = Agreement.PrivateKey()
    var hello: Data { ephemeral.publicKey.rawRepresentation }

    /// The WebSocket upgrade carries the bearer. Both client Noise payloads are empty.
    func finish(_ reply: Data) throws -> (Data, MuseTransport) {
        guard (96...128 * 1024).contains(reply.count) else { throw NoiseError.invalid }
        var transcript = Transcript()
        transcript.mix(hello)
        transcript.mix(Data())

        let remote = reply.prefix(32)
        transcript.mix(remote)
        let ee = try transcript.agree(ephemeral, remote)
        let encryptedKey = reply.dropFirst(32).prefix(48)
        let remoteStatic = try ee.open(encryptedKey, authenticating: transcript.hash)
        transcript.mix(encryptedKey)

        let es = try transcript.agree(ephemeral, remoteStatic)
        let payload = reply.dropFirst(80)
        _ = try es.open(payload, authenticating: transcript.hash)
        transcript.mix(payload)

        let identity = Agreement.PrivateKey()
        let key = try es.seal(identity.publicKey.rawRepresentation, authenticating: transcript.hash)
        transcript.mix(key)
        let se = try transcript.agree(identity, remote)
        let tag = try se.seal(Data(), authenticating: transcript.hash)
        return (key + tag, transcript.split())
    }
}
