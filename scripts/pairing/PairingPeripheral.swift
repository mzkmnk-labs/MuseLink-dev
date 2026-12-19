// Adapted from the Muse Gadget SDK (cc3091e), ble_server.py and pair.py.
// Copyright (c) Meta Platforms, Inc. and affiliates. Apache-2.0.
// CoreBluetooth peripheral with targeted notifications and local consent.
import CoreBluetooth
import Foundation

/// All callbacks, approval decisions and commits are serialized on the main queue.
@MainActor
final class PairingPeripheral: NSObject, @preconcurrency CBPeripheralManagerDelegate {
    private let service = CBMutableService(type: CBUUID(string: "7fdd3d1c-38ea-46cf-8b46-314ecf5f240c"), primary: true)
    private let rx = CBMutableCharacteristic(type: CBUUID(string: "4d593029-28a2-4a6e-a1f0-3c2d5e8f9b01"),
                                             properties: [.write, .writeWithoutResponse], value: nil, permissions: [.writeable])
    private let tx = CBMutableCharacteristic(type: CBUUID(string: "d75dc4ca-7b2b-4e9c-8f0a-1d2e3f4a5b6c"),
                                             properties: [.read, .notify], value: nil, permissions: [.readable])
    private lazy var manager = CBPeripheralManager(delegate: self, queue: .main,
        options: [CBPeripheralManagerOptionShowPowerAlertKey: false])
    private let identity = SetupIdentity.random()
    private let token: String
    private let transfer: Transfer
    private let end = ContinuousClock.now + .seconds(600)
    private var published = false
    private var central: CBCentral?
    private var exchange: PairingExchange?
    private var approval: OwnerApproval?
    private var frames = SetupFrames()
    private var pending = [Data]()
    private var last = Data()
    private var verification: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var result: PairingNotice?

    init(token: String, transfer: Transfer) {
        self.token = token
        self.transfer = transfer
    }

    func start() {
        _ = manager
        arm(until: end)
    }

    private func arm(until deadline: ContinuousClock.Instant) {
        timer?.cancel()
        timer = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) }
            catch { return }
            self?.stop(.timeout)
        }
    }

    private func reset() {
        exchange?.close()
        exchange = nil
        central = nil
        approval?.dismiss()
        approval = nil
        verification?.cancel()
        verification = nil
        frames = SetupFrames()
        last = Data()
        pending.removeAll()
    }

    private func stop(_ reason: PairingNotice) -> Never {
        let final = result ?? reason
        timer?.cancel()
        reset()
        if manager.state == .poweredOn {
            manager.stopAdvertising()
            manager.removeAllServices()
        }
        final.write()
        exit(final == .saved ? 0 : 1)
    }

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        switch peripheral.state {
        case .poweredOn:
            guard !published else { return }
            published = true
            service.characteristics = [rx, tx]
            peripheral.add(service)
        case .unknown, .resetting:
            if published { stop(.unavailable) }
        default: stop(.unavailable)
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        guard error == nil else { stop(.unavailable) }
        advertise()
    }

    private func advertise() {
        manager.startAdvertising([CBAdvertisementDataLocalNameKey: "MG-mac",
                                  CBAdvertisementDataServiceUUIDsKey: [service.uuid]])
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        guard error == nil else { stop(.unavailable) }
        if central == nil { PairingNotice.ready.write() }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central phone: CBCentral,
                           didSubscribeTo characteristic: CBCharacteristic) {
        guard characteristic.uuid == tx.uuid, central == nil, result == nil else { return }
        manager.stopAdvertising()
        central = phone
        let session = PairingExchange(identity: identity, sdkToken: token)
        exchange = session
        arm(until: min(end, session.deadline))
        PairingNotice.connected.write()
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central phone: CBCentral,
                           didUnsubscribeFrom characteristic: CBCharacteristic) {
        guard characteristic.uuid == tx.uuid, central?.identifier == phone.identifier else { return }
        if let result { stop(result) }
        reset()
        PairingNotice.disconnected.write()
        arm(until: end)
        advertise()
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        guard request.characteristic.uuid == tx.uuid, request.central.identifier == central?.identifier else {
            peripheral.respond(to: request, withResult: .insufficientAuthorization)
            return
        }
        guard request.offset <= last.count else {
            peripheral.respond(to: request, withResult: .invalidOffset)
            return
        }
        request.value = last.dropFirst(request.offset)
        peripheral.respond(to: request, withResult: .success)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        guard let first = requests.first else { return }
        guard let exchange, result == nil else {
            peripheral.respond(to: first, withResult: .writeNotPermitted)
            return
        }
        // Validate an entire ATT transaction before accepting any part of it.
        var incoming = frames
        var messages = [Data]()
        for request in requests {
            guard request.characteristic.uuid == rx.uuid, request.central.identifier == central?.identifier else {
                peripheral.respond(to: request, withResult: .insufficientAuthorization)
                return
            }
            guard request.offset == 0, let value = request.value, !value.isEmpty, value.count <= 512 else {
                peripheral.respond(to: request, withResult: .invalidAttributeValueLength)
                return
            }
            do {
                if let message = try incoming.accept(value) { messages.append(message) }
            } catch {
                peripheral.respond(to: request, withResult: .invalidPdu)
                stop(.invalid)
            }
        }
        frames = incoming
        peripheral.respond(to: first, withResult: .success)
        for message in messages where result == nil {
            perform(for: exchange) { try exchange.receive(message) }
        }
    }

    private func perform(for session: PairingExchange, _ work: () throws -> [PairingExchange.Step]) {
        guard exchange === session, result == nil, let central else { return }
        guard ContinuousClock.now < end else { stop(.timeout) }
        do {
            for step in try work() {
                switch step {
                case .notice(let event):
                    event.write()
                    if event == .prompt { ask(session) }
                case .packet(let bytes):
                    let packets = try SetupFrames.split(bytes, maximum: central.maximumUpdateValueLength)
                    guard pending.count + packets.count <= 512 else { stop(.invalid) }
                    pending += packets
                case .verify(let record):
                    verify(record, for: session)
                case .finish(let notice):
                    result = notice
                }
            }
            arm(until: result == nil ? min(end, session.deadline) : .now + .seconds(5))
            flush()
        } catch let reason as PairingNotice { stop(reason) }
        catch { stop(.invalid) }
    }

    private func ask(_ session: PairingExchange) {
        let dialog = OwnerApproval()
        approval = dialog
        dialog.show { [weak self, weak session] allowed in
            guard let self, let session, self.exchange === session else { return }
            self.approval?.dismiss()
            self.approval = nil
            guard allowed else { self.stop(.denied) }
            self.perform(for: session) { try session.approve() }
        }
    }

    private func verify(_ record: MusePairingRecord, for session: PairingExchange) {
        verification = Task { [weak self, weak session] in
            guard !Task.isCancelled else { return }
            let valid = await PairingVerifier.verify(record)
            guard !Task.isCancelled, let self, let session else { return }
            self.perform(for: session) {
                try session.verified(valid) { record in
                    do { try self.transfer.save(record) }
                    catch CocoaError.fileWriteFileExists { throw PairingNotice.exists }
                }
            }
        }
    }

    private func flush() {
        guard let central, let exchange else { return }
        // A readiness callback can win the race with the timeout timer after
        // the Mac wakes. Do not resume a blocked exchange past its deadline.
        if result == nil, ContinuousClock.now >= min(end, exchange.deadline) { stop(.timeout) }
        while let next = pending.first {
            // CoreBluetooth returns false on backpressure. Keep the head queued
            // until peripheralManagerIsReady, preserving the encrypted counters.
            guard manager.updateValue(next, for: tx, onSubscribedCentrals: [central]) else { return }
            last = pending.removeFirst()
        }
        // Give the central time to consume the final encrypted status.
        if result != nil { arm(until: .now + .milliseconds(1500)) }
    }

    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        flush()
    }
}
