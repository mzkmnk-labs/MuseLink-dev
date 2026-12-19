import CryptoKit
import Foundation
@preconcurrency import Network

/// Short-lived, loopback-only channel to the owner’s UI test.
struct PilotBox {
    static let offerKey = "MUSELINK_PILOT_OFFER_V2"
    static let prefix = "MusePilot.2."
    // Base64 JPEG (160 KiB), OCR (24 KiB), controls, local ambiguity
    // exclusions, and the authenticated packet header.
    static let maxSize = 224 * 1024
    private var tx: SymmetricKey
    private var rx: SymmetricKey
    private var sent: UInt64 = 0
    private var received: UInt64 = 0

    init(ticket: TapTicket, peer: Curve25519.KeyAgreement.PublicKey, runner: Bool) throws {
        let shared = try ticket.key.sharedSecretFromKeyAgreement(with: peer)
        let local = ticket.key.publicKey.rawRepresentation
        let salt = runner ? local + peer.rawRepresentation : peer.rawRepresentation + local
        func direction(_ towardApp: Bool) -> SymmetricKey {
            let label = towardApp ? "MusePilot.v2.toApp" : "MusePilot.v2.toRunner"
            return shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt,
                                                  sharedInfo: Data(label.utf8), outputByteCount: 32)
        }
        tx = direction(runner)
        rx = direction(!runner)
    }

    // Authenticate every packet's position independently in each direction.
    private static func sequence(_ number: UInt64) -> Data {
        return withUnsafeBytes(of: number.bigEndian) { Data($0) }
    }

    mutating func encode(_ packet: PilotPacket, now: TimeInterval = Date().timeIntervalSince1970) throws -> Data {
        var bits = now.bitPattern.bigEndian
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let body = try encoder.encode(packet)
        let bytes = withUnsafeBytes(of: &bits) { Data($0) } + body
        let result = try ChaChaPoly.seal(bytes, using: tx, authenticating: Self.sequence(sent)).combined
        guard result.count <= Self.maxSize else { throw TapFault.invalid }
        sent += 1
        return result
    }

    mutating func decode(_ data: Data, now: TimeInterval = Date().timeIntervalSince1970) throws -> PilotPacket {
        guard (37...Self.maxSize).contains(data.count) else { throw TapFault.invalid }
        let sealed = try ChaChaPoly.SealedBox(combined: data)
        let bytes = try ChaChaPoly.open(sealed, using: rx, authenticating: Self.sequence(received))
        guard bytes.count > 8 else { throw TapFault.invalid }
        let stamp = bytes.prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        let packet = try JSONDecoder().decode(PilotPacket.self, from: bytes.dropFirst(8))
        let age = now - Double(bitPattern: stamp)
        guard (0...(packet == .commit ? 0.8 : 6)).contains(age) else { throw TapFault.timeout }
        received += 1
        return packet
    }
}

@MainActor final class PilotWire {
    private var box: PilotBox
    private let socket: NWConnection
    private(set) var closed = false
    private var pending: CheckedContinuation<Data, Error>?

    private init(_ socket: NWConnection, box: PilotBox) {
        self.box = box
        self.socket = socket
        socket.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .failed, .cancelled: self?.close()
                default: break
                }
            }
        }
        socket.start(queue: .main)
    }

    static func connect(marker: String, ticket: TapTicket) throws -> PilotWire {
        guard let response = TapTicket.Response(marker),
              let port = NWEndpoint.Port(rawValue: response.port) else { throw TapFault.invalid }
        return try PilotWire(NWConnection(host: .ipv4(.loopback), port: port, using: .tcp),
                             box: PilotBox(ticket: ticket, peer: response.peer, runner: true))
    }

    static func accept(_ offer: TapTicket.Offer, marker: @escaping @MainActor (String) -> Void) async throws -> PilotWire {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let server = try NWListener(using: parameters)
        let ticket = TapTicket()
        let keys = try PilotBox(ticket: ticket, peer: offer.peer, runner: false)
        @MainActor final class Waiter {
            var selected: NWConnection?
            var failed = false
        }
        let waiter = Waiter()
        server.stateUpdateHandler = { state in
            MainActor.assumeIsolated {
                switch state {
                case .ready:
                    guard let port = server.port, port.rawValue >= 1024 else { waiter.failed = true; return }
                    marker(PilotBox.prefix + String(port.rawValue) + "." + ticket.encoded)
                case .failed: waiter.failed = true
                default: break
                }
            }
        }
        server.newConnectionHandler = { connection in
            MainActor.assumeIsolated {
                guard waiter.selected == nil, case .hostPort(.ipv4(let address), _) = connection.endpoint,
                      address == .loopback else { connection.cancel(); return }
                waiter.selected = connection
            }
        }
        server.start(queue: .main)
        defer {
            server.stateUpdateHandler = nil
            server.newConnectionHandler = nil
            server.cancel()
        }
        let deadline = ContinuousClock.now + .seconds(12)
        while !Task.isCancelled && ContinuousClock.now < deadline && Date().timeIntervalSince1970 < offer.until {
            if waiter.failed { throw TapFault.unavailable }
            if let connection = waiter.selected { return PilotWire(connection, box: keys) }
            try await Task.sleep(for: .milliseconds(30))
        }
        throw TapFault.timeout
    }

    func send(_ packet: PilotPacket) throws {
        guard !closed, !Task.isCancelled else { throw TapFault.stopped }
        let sealed = try box.encode(packet)
        var count = UInt32(sealed.count).bigEndian
        let frame = withUnsafeBytes(of: &count) { Data($0) } + sealed
        socket.send(content: frame, completion: .contentProcessed { [weak self] error in
            if error != nil { MainActor.assumeIsolated { self?.close() } }
        })
    }

    func next(until: ContinuousClock.Instant) async throws -> PilotPacket {
        guard !closed && pending == nil && .now < until else { throw TapFault.timeout }
        let timer = Task { [weak self] in
            do { try await Task.sleep(until: until, clock: .continuous) } catch { return }
            self?.close(TapFault.timeout)
        }
        defer { timer.cancel() }
        let header = try await receive(4)
        let length = header.reduce(0) { ($0 << 8) | Int($1) }
        guard (37...PilotBox.maxSize).contains(length) else { throw TapFault.invalid }
        let body = try await receive(length)
        guard .now < until else { throw TapFault.timeout }
        try Task.checkCancellation()
        return try box.decode(body)
    }

    private func receive(_ n: Int) async throws -> Data {
        guard !closed && !Task.isCancelled else { throw TapFault.lost }
        return try await withCheckedThrowingContinuation { callback in
            pending = callback
            socket.receive(minimumIncompleteLength: n, maximumLength: n) { [weak self] data, _, _, error in
                MainActor.assumeIsolated {
                    guard let self, let continuation = self.pending else { return }
                    guard error == nil, let data, data.count == n else { self.close(); return }
                    self.pending = nil
                    continuation.resume(returning: data)
                }
            }
        }
    }

    func close(_ reason: Error = TapFault.lost) {
        guard !closed else { return }
        closed = true
        socket.stateUpdateHandler = nil
        socket.cancel()
        let continuation = pending
        pending = nil
        continuation?.resume(throwing: reason)
    }
}
