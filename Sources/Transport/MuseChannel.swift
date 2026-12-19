// Based on Muse Gadget SDK linux/src/musegadget/link_client.py and
// noise/transport.py (cc3091e). Copyright (c) Meta Platforms, Inc. and
// affiliates. Licensed under Apache-2.0. Adapted for one iPhone screen session.
import Foundation

/// One channel per WebSocket. The caller sends every returned packet in order
/// before processing the next message and discards this channel on a failed send.
final class MuseChannel {
    struct Delivery {
        var packets: [Data] = []
        var registered = false
        var pilotSteps: [(String, PilotCommand)] = []
    }

    private enum Phase {
        case fresh, hello(MuseHandshake), ready(MuseTransport), control(MuseTransport), closed
    }

    private var phase = Phase.fresh
    private var frames = MuseFrames()
    private var messages = MuseMessages()
    private var control: GadgetControl
    private var pending = Set<String>()

    init(roaming: Bool) {
        control = GadgetControl(roaming: roaming)
    }

    func begin() throws -> Data {
        try perform(.handshakeFailed) {
            guard case .fresh = phase else { throw LinkFailure.stopped(.handshakeFailed) }
            let handshake = MuseHandshake()
            phase = .hello(handshake)
            return handshake.hello
        }
    }

    func authenticate(_ response: Data) throws -> Data {
        try perform(.invalidHandshake) {
            guard case .hello(let handshake) = phase else { throw LinkFailure.stopped(.invalidHandshake) }
            let (reply, transport) = try handshake.finish(response)
            phase = .ready(transport)
            return reply
        }
    }

    func register(node: String) throws -> [Data] {
        try perform(.rejected) {
            guard case .ready(let transport) = phase, !node.isEmpty else { throw LinkFailure.stopped(.rejected) }
            let request = try MuseControlStream.message(control.registration(node: node))
            let opening = try transport.packets(MuseControlStream.opening())
            let registration = try transport.packets(request)
            phase = .control(transport)
            return opening + registration
        }
    }

    func receive(_ frame: Data) throws -> Delivery {
        try perform(.disconnected) {
            guard case .control(let transport) = phase, frame.count <= 128 * 1024 else {
                throw LinkFailure.stopped(.disconnected)
            }
            var delivery = Delivery()
            guard let envelope = try frames.accept(transport.open(frame)),
                  let body = try MuseControlStream.response(envelope) else { return delivery }
            messages.append(body.data)
            while let message = try messages.next() {
                switch control.accept(message) {
                case .registered:
                    delivery.registered = true
                case .unpaired:
                    throw LinkFailure.stopped(.unpaired)
                case .rejected:
                    throw LinkFailure.stopped(.rejected)
                case .reply(let response):
                    delivery.packets += try transport.packets(MuseControlStream.message(response))
                case .pilot(let id, let command):
                    pending.insert(id)
                    delivery.pilotSteps.append((id, command))
                case .ignore:
                    continue
                }
            }
            if body.ended { throw LinkFailure.stopped(.disconnected) }
            return delivery
        }
    }

    func reportPilot(_ response: PilotReply, for id: String) throws -> [Data] {
        try perform(.disconnected) {
            guard case .control(let transport) = phase, pending.remove(id) != nil else {
                throw LinkFailure.stopped(.disconnected)
            }
            return try transport.packets(MuseControlStream.message(response.message(id: id)))
        }
    }

    /// No retry after a failed read or write. Drop both directions and
    /// expose only a fixed diagnostic, never a native error or peer data.
    private func perform<T>(_ fallback: Mark, _ operation: () throws -> T) throws -> T {
        do {
            return try operation()
        } catch {
            phase = .closed
            throw error as? LinkFailure ?? LinkFailure.stopped(fallback)
        }
    }
}

private extension MuseTransport {
    func packets(_ request: Data) throws -> [Data] {
        try MuseFrames.split(request).map(seal)
    }
}
