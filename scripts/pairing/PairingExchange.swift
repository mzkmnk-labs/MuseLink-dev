// Adapted from the Muse Gadget SDK (cc3091e), ble_setup.py, network.py,
// pair.py and muse_api.py. Copyright (c) Meta Platforms, Inc. and affiliates.
// Apache-2.0. Swift adaptation for local consent and one-use credential transfer.
import Foundation

/// Only fixed messages cross the console boundary.
enum PairingNotice: String, Error {
    case ready = "READY MG-mac"
    case saved = "P00 Pairing file saved. Transfer it privately to your iPhone."
    case connected = "P01 A phone connected."
    case prompt = "P02 If you started this pairing, choose Allow connection or press Return within 90 seconds."
    case rejected = "P03 Device credentials could not be verified."
    case exists = "P04 A pairing file already exists. Move it before pairing again."
    case unavailable = "P05 Bluetooth is unavailable. Check Bluetooth and its permission."
    case invalidToken = "P06 Supply an SDK token at the hidden prompt or use --token-file PATH."
    case timeout = "P07 Pairing timed out."
    case scan = "P08 Received an encrypted network request."
    case current = "P09 Choose Use current connection. No Wi-Fi password is needed."
    case denied = "P10 Connection declined."
    case invalid = "P11 Invalid pairing exchange."
    case disconnected = "P12 Phone disconnected. Waiting for a new connection."
    case storage = "P13 Could not save the pairing file securely."

    func write() {
        FileHandle.standardOutput.write(Data((rawValue + "\n").utf8))
    }
}

/// A single subscription owns one exchange. Never reuse an exchange on reconnect.
final class PairingExchange {
    enum Step {
        case packet(Data)
        case notice(PairingNotice)
        case verify(MusePairingRecord)
        case finish(PairingNotice)
    }

    private enum Phase { case connected, hello, approval, confirmed, verifying, closed }
    private let identity: SetupIdentity
    private let sdkToken: String
    private let handshake: (SetupJSON, SetupIdentity) throws -> SetupWire
    private var phase = Phase.connected
    private var wire: SetupWire?
    private var scanPending = false
    private var credentials: MusePairingRecord?
    private(set) var deadline: ContinuousClock.Instant

    init(identity: SetupIdentity, sdkToken: String, now: ContinuousClock.Instant = .now,
         handshake: @escaping (SetupJSON, SetupIdentity) throws -> SetupWire = {
             try SetupWire(hello: $0, identity: $1)
         }) {
        self.identity = identity
        self.sdkToken = sdkToken
        self.handshake = handshake
        deadline = now + .seconds(60)
    }

    func close() {
        phase = .closed
        wire = nil
        credentials = nil
        scanPending = false
    }

    private func checked(_ now: ContinuousClock.Instant, _ work: () throws -> [Step]) throws -> [Step] {
        do {
            guard phase != .closed else { throw PairingNotice.invalid }
            guard now < deadline else { throw PairingNotice.timeout }
            return try work()
        } catch {
            close()
            throw (error as? PairingNotice) ?? .invalid
        }
    }

    func receive(_ data: Data, now: ContinuousClock.Instant = .now) throws -> [Step] {
        try checked(now) {
            guard let envelope = try JSONSerialization.jsonObject(with: data) as? SetupJSON,
                  let action = envelope["action"] as? String else { throw PairingNotice.invalid }
            switch action {
            case "get_device_info":
                return [.packet(try JSONSerialization.data(withJSONObject: identity.info))]
            case "pairing_client_hello" where phase == .connected:
                let wire = try handshake(envelope, identity)
                self.wire = wire
                phase = .hello
                deadline = now + .seconds(60)
                return [.packet(try JSONSerialization.data(withJSONObject: wire.ready))]
            case "pairing_encrypted":
                guard let wire else { throw PairingNotice.invalid }
                let command = try wire.open(envelope)
                guard let kind = command["action"] as? String else { throw PairingNotice.invalid }
                if phase == .hello {
                    guard kind == "pairing_client_finished", command.count == 1 else { throw PairingNotice.invalid }
                    phase = .approval
                    deadline = now + .seconds(90)
                    return [.notice(.prompt)]
                }
                switch (phase, kind) {
                case (.approval, "wifi_scan"):
                    scanPending = true
                    return [.notice(.scan)]
                case (.confirmed, "wifi_scan"):
                    return try [.notice(.scan)] + scanResult(wire)
                case (.confirmed, "provision_v2"):
                    return try provision(command, wire, now)
                case (.verifying, "provision_v2"):
                    return [try status("error_operation_in_progress", wire)]
                default: throw PairingNotice.invalid
                }
            default: throw PairingNotice.invalid
            }
        }
    }

    func approve(now: ContinuousClock.Instant = .now) throws -> [Step] {
        try checked(now) {
            guard phase == .approval, let wire else { throw PairingNotice.invalid }
            phase = .confirmed
            deadline = now + .seconds(120)
            let confirmed = try wire.seal(["type": "status", "status": "pairing_confirmed", "sdk_token": sdkToken])
            var events = [Step.packet(confirmed)]
            if scanPending {
                scanPending = false
                events += try scanResult(wire)
            }
            return events
        }
    }

    private func scanResult(_ wire: SetupWire) throws -> [Step] {
        let entry: SetupJSON = ["ssid": "Use current connection", "secure": false, "rssi": -40]
        let reply = try wire.seal(["type": "wifi_scan_result", "networks": [entry]])
        return [.packet(reply), .notice(.current)]
    }

    private func status(_ value: String, _ wire: SetupWire) throws -> Step {
        .packet(try wire.seal(["type": "status", "status": value]))
    }

    private func provision(_ command: SetupJSON, _ wire: SetupWire, _ now: ContinuousClock.Instant) throws -> [Step] {
        // Drop both Wi-Fi fields and any unrecognized fields. The SDK token and
        // node ID always come from this Mac, never from peer-supplied values.
        guard command["token_type"] as? String == "device",
              command["ssid"] is String, command["password"] is String,
              let access = command["access_token"] as? String, MusePairingRecord.credential(access),
              let refresh = command["refresh_token"] as? String, MusePairingRecord.credential(refresh)
        else { return try end("error_missing_credentials", .rejected, wire) }
        func endpoint(_ key: String) -> String? {
            guard let value = command[key] else { return "" }
            return value as? String
        }
        guard let legacy = endpoint("api_url"), MuseServerHosts.apiAllowed(legacy),
              let api = endpoint("api_url_v2"), MuseServerHosts.apiAllowed(api),
              let host = endpoint("noise_host"), MuseServerHosts.noiseAllowed(host)
        else { return try end("error_invalid_host", .rejected, wire) }
        let hint = command["preferred_vm_id"] as? String ?? ""
        let preferred = hint.utf8.count <= 64 && MusePairingRecord.credential(hint) ? hint : ""
        let record = MusePairingRecord(node_id: identity.node, access_token: access, refresh_token: refresh,
                                       api_url: legacy, api_url_v2: api, noise_host: host,
                                       preferred_vm_id: preferred, sdk_token: sdkToken)
        credentials = record
        phase = .verifying
        deadline = now + .seconds(120)
        return try [status("wifi_connecting", wire), status("wifi_connected", wire), .verify(record)]
    }

    func verified(_ valid: Bool, now: ContinuousClock.Instant = .now,
                  save: (MusePairingRecord) throws -> Void) throws -> [Step] {
        try checked(now) {
            guard phase == .verifying, let wire, let credentials else { throw PairingNotice.invalid }
            guard valid else { return try end("auth_failed", .rejected, wire) }
            do { try save(credentials) }
            catch { return try end("error_storage", (error as? PairingNotice) ?? .storage, wire) }
            return try end("auth_ok", .saved, wire)
        }
    }

    private func end(_ status: String, _ notice: PairingNotice, _ wire: SetupWire) throws -> [Step] {
        defer { close() }
        return [try self.status(status, wire), .finish(notice)]
    }
}

enum PairingVerifier {
    static func request(_ record: MusePairingRecord) -> URLRequest? {
        guard MuseServerHosts.apiAllowed(record.api_url), MuseServerHosts.apiAllowed(record.api_url_v2),
              MuseServerHosts.noiseAllowed(record.noise_host), MusePairingRecord.credential(record.access_token),
              let url = URL(string: MuseServerHosts.apiRoot(record.api_url_v2) + "/fetch_vms")
        else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("Bearer " + record.access_token, forHTTPHeaderField: "Authorization")
        request.setValue("1.0.0", forHTTPHeaderField: "X-API-Version")
        return request
    }

    static func accepts(_ data: Data, status: Int?) -> Bool {
        status == 200 && MuseVM.available(in: data)?.isEmpty == false
    }

    static func verify(_ record: MusePairingRecord) async -> Bool {
        guard let request = request(record) else { return false }
        let session = MuseHTTP.session()
        defer { session.invalidateAndCancel() }
        guard let (data, response) = try? await session.data(for: request) else { return false }
        return accepts(data, status: (response as? HTTPURLResponse)?.statusCode)
    }
}
