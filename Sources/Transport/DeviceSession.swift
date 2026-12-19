// Based on the official Muse Gadget SDK (cc3091e), muse_api.py,
// service.py and link_client.py. Copyright Meta Platforms, Inc. and
// affiliates. Apache-2.0. Adapted to Swift, ephemeral URLSession and a
// single foreground session with bounded recovery before registration.
import Foundation

@MainActor final class GadgetSession {
    private var record: MusePairingRecord
    private let roaming: Bool
    private let pilot: @MainActor (PilotCommand) async -> PilotReply
    private let http = MuseHTTP.session()
    private var socket: URLSessionWebSocketTask?
    private var backoff: Task<Void, Error>?
    private var started = false
    private var refreshed = false
    private(set) var closed = false

    init(record: MusePairingRecord, roaming: Bool,
         pilot: @escaping @MainActor (PilotCommand) async -> PilotReply) {
        self.record = record
        self.roaming = roaming
        self.pilot = pilot
    }

    func close() {
        guard !closed else { return }
        closed = true
        backoff?.cancel()
        backoff = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        http.invalidateAndCancel()
    }

    func run(report: (Mark) -> Void) async throws {
        guard !started else { throw CancellationError() }
        started = true
        defer { close() }
        do {
            try await withTaskCancellationHandler {
                try await connect(report: report)
            } onCancel: { [weak self] in
                Task { @MainActor in self?.close() }
            }
        } catch {
            try checkActive()
            // No URL, peer payload or server error escapes to the journal.
            throw error as? LinkFailure ?? LinkFailure.stopped(.disconnected)
        }
    }

    private func checkActive() throws {
        guard !closed else { throw CancellationError() }
        try Task.checkCancellation()
    }

    private func emit(_ mark: Mark, to report: (Mark) -> Void) throws {
        try checkActive()
        report(mark)
        // The owner can stop synchronously from any progress callback.
        try checkActive()
    }

    // MARK: - Device API

    private enum Endpoint: String {
        case lookup = "/fetch_vms", refresh = "/device_token/refresh", wake = "/vm/wake"
    }

    private func request(_ endpoint: Endpoint, token: String,
                         body: [String: String]? = nil) async throws -> (Data, HTTPURLResponse) {
        try checkActive()
        guard let url = URL(string: MuseOrigin.api(record) + endpoint.rawValue),
              MusePairingRecord.credential(token) else { throw LinkFailure.stopped(.serviceError) }
        var request = URLRequest(url: url, timeoutInterval: endpoint == .wake ? 10 : 15)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if endpoint != .refresh { request.setValue("1.0.0", forHTTPHeaderField: "X-API-Version") }
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        let result: (Data, URLResponse)
        do { result = try await http.data(for: request) }
        catch {
            try checkActive()
            throw LinkFailure.stopped(.networkError)
        }
        try checkActive()
        guard let response = result.1 as? HTTPURLResponse else { throw LinkFailure.stopped(.serviceError) }
        return (result.0, response)
    }

    private func refresh(report: (Mark) -> Void) async throws {
        // Only a rejected device lookup may initiate one rotation. A second
        // attempt after an ambiguous response could lose the pairing.
        guard !refreshed, let raw = record.refresh_token.components(separatedBy: ":").last,
              !raw.isEmpty else { throw LinkFailure.stopped(.tokenExpired) }
        refreshed = true
        try emit(.refreshing, to: report)
        var body = ["device_id": record.node_id]
        if let sdk = record.sdk_token, !sdk.isEmpty { body["sdk_token"] = sdk }
        let (data, response) = try await request(.refresh, token: "hatch_refresh:\(raw)", body: body)
        switch response.statusCode {
        case 401: throw LinkFailure.stopped(.tokenExpired)
        case 403: throw LinkFailure.stopped(.denied)
        case 429: throw LinkFailure.stopped(.rateLimited)
        case 200...299: break
        default: throw LinkFailure.stopped(.serviceError)
        }
        guard data.count <= 65_536,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw LinkFailure.stopped(.serviceError) }
        let tokens = root["payload"] as? [String: Any] ?? root
        guard let access = tokens["access_token"] as? String, MusePairingRecord.credential(access),
              let refresh = tokens["refresh_token"] as? String, MusePairingRecord.credential(refresh)
        else { throw LinkFailure.stopped(.serviceError) }
        var next = record
        next.access_token = access
        next.refresh_token = refresh
        guard PairingVault.store(next) else { throw LinkFailure.stopped(.storageFailed) }
        record = next
    }

    private func lookup(pinned: String?, report: (Mark) -> Void) async throws -> (id: String, token: String) {
        while true {
            try emit(.lookingUp, to: report)
            let (data, response) = try await request(.lookup, token: record.access_token)
            switch response.statusCode {
            case 401:
                try await refresh(report: report)
                continue
            case 403: throw LinkFailure.stopped(.denied)
            case 429: throw LinkFailure.stopped(.rateLimited)
            case 200...299: break
            default: throw LinkFailure.stopped(.serviceError)
            }
            guard let vms = MuseVM.available(in: data) else { throw LinkFailure.stopped(.serviceError) }
            let preference = pinned ?? record.preferred_vm_id
            guard let selected = MuseVMSelector.select(from: vms, preferred: preference),
                  !selected.sessionId.isEmpty, pinned == nil || selected.sessionId == pinned
            else { throw LinkFailure.stopped(.noVM) }
            return (selected.sessionId, selected.vm.vmToken)
        }
    }

    private func wake(_ id: String, report: (Mark) -> Void) async throws {
        let gate = MuseWakeGate()
        let result: Mark
        if let held = gate.reserve() {
            result = held
        } else {
            try emit(.waking, to: report)
            let answer = try? await request(.wake, token: record.access_token, body: ["vm_id": id])
            try checkActive()
            result = gate.finish(answer?.1)
        }
        // A roaming runner can foreground Muse on an unavailable wake.
        // Neither that handoff nor a new launch overrides a throttle.
        if result == .wakeLimited || (result == .wakeUnavailable && !roaming) {
            throw LinkFailure.stopped(result)
        }
        try emit(result, to: report)
    }

    // MARK: - WebSocket upgrade and Noise handshake

    private func gateway(id: String, token: String) throws -> URLSessionWebSocketTask {
        var parts = MuseOrigin.gateway(record)
        parts.path = "/v1/noise"
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")
        guard let encoded = id.addingPercentEncoding(withAllowedCharacters: safe) else {
            throw LinkFailure.stopped(.noVM)
        }
        parts.percentEncodedQuery = "vm_id=" + encoded
        guard let url = parts.url else { throw LinkFailure.stopped(.noVM) }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let ws = http.webSocketTask(with: request)
        ws.maximumMessageSize = 128 * 1024
        return ws
    }

    private struct OpeningFailure: Error {
        let mark: Mark
        let retryAfter: TimeInterval?
    }

    private static func watchdog(_ ws: URLSessionWebSocketTask,
                                 until deadline: ContinuousClock.Instant = .now + .seconds(20)) -> Task<Void, Error> {
        Task {
            try await Task.sleep(until: deadline)
            ws.cancel()
        }
    }

    private func hello(_ packet: Data, on ws: URLSessionWebSocketTask, report: (Mark) -> Void) async throws -> Data {
        let deadline = ContinuousClock.now + .seconds(20)
        let timeout = Self.watchdog(ws, until: deadline)
        defer { timeout.cancel() }
        ws.resume()
        let reply: URLSessionWebSocketTask.Message
        do {
            try await ws.send(.data(packet))
            try emit(.helloSent, to: report)
            reply = try await ws.receive()
        } catch {
            try checkActive()
            let response = ws.response as? HTTPURLResponse
            let mark = ContinuousClock.now >= deadline ? Mark.socketTimeout
                : MuseUpgrade.failure(status: response?.statusCode, error: error)
            throw OpeningFailure(mark: mark, retryAfter: MuseUpgrade.retryAfter(response))
        }
        try checkActive()
        guard case .data(let data) = reply else { throw LinkFailure.stopped(.invalidHandshake) }
        try emit(.helloReceived, to: report)
        return data
    }

    private func connect(report: (Mark) -> Void) async throws {
        var pinned: String?
        var retries = 0
        var attemptedWake = false
        let retryDeadline = ContinuousClock.now + .seconds(30)
        while true {
            let lease = try await lookup(pinned: pinned, report: report)
            pinned = lease.id
            try emit(.handshake, to: report)
            let ws = try gateway(id: lease.id, token: lease.token)
            socket = ws
            let channel = MuseChannel(roaming: roaming)
            let reply: Data
            do {
                reply = try await hello(channel.begin(), on: ws, report: report)
            } catch let failure as OpeningFailure {
                ws.cancel()
                socket = nil
                let mark = failure.mark
                let routing = [.gateway502, .gateway503, .gateway504].contains(mark)
                let wait = MuseUpgrade.delay(mark, retries: retries, minimum: failure.retryAfter)
                guard routing || wait != nil else { throw LinkFailure.stopped(mark) }
                try emit(mark, to: report)
                guard let wait else { throw LinkFailure.stopped(.unreachable) }
                guard ContinuousClock.now + .seconds(wait) <= retryDeadline else {
                    throw LinkFailure.stopped(failure.retryAfter == nil ? .unreachable : .rateLimited)
                }
                if routing && !attemptedWake {
                    attemptedWake = true
                    try await wake(lease.id, report: report)
                }
                try emit(.reconnecting, to: report)
                retries += 1
                let pause = Task { try await Task.sleep(for: .seconds(wait)) }
                backoff = pause
                try await pause.value
                backoff = nil
                continue
            }

            // Once routed, never reconnect or reuse cipher state. A failed
            // send may already have delivered part or all of its message.
            try await send([channel.authenticate(reply)], on: ws)
            try emit(.registering, to: report)
            try await send(channel.register(node: record.node_id), on: ws)
            try await serve(channel, on: ws, report: report)
            return
        }
    }

    // MARK: - Ordered control stream

    private func send(_ packets: [Data], on ws: URLSessionWebSocketTask) async throws {
        for packet in packets {
            try checkActive()
            try await ws.send(.data(packet))
        }
        try checkActive()
    }

    private func serve(_ channel: MuseChannel, on ws: URLSessionWebSocketTask,
                       report: (Mark) -> Void) async throws {
        let registrationTimeout = Self.watchdog(ws)
        // Like the SDK, keep an idle socket alive and abandon it if a pong
        // never arrives. Pings carry no application data or cipher state.
        let heartbeat = Task {
            while true {
                try await Task.sleep(for: .seconds(20))
                let pongTimeout = Self.watchdog(ws)
                ws.sendPing { error in
                    pongTimeout.cancel()
                    if error != nil { ws.cancel() }
                }
            }
        }
        defer {
            registrationTimeout.cancel()
            heartbeat.cancel()
        }
        while true {
            let message = try await ws.receive()
            try checkActive()
            guard case .data(let frame) = message else { continue }
            let delivery = try channel.receive(frame)
            if delivery.registered {
                registrationTimeout.cancel()
                try emit(.live, to: report)
            }
            try await send(delivery.packets, on: ws)
            for (id, command) in delivery.pilotSteps {
                try checkActive()
                let reply = await pilot(command)
                try checkActive()
                try await send(channel.reportPilot(reply, for: id), on: ws)
                switch reply {
                case .image: try emit(.pilotSent, to: report)
                case .inputPending: try emit(.pilotPendingSent, to: report)
                case .ownerRequired, .timeLimit, .finished, .interrupted: return
                case .refused: try emit(.refused, to: report)
                case .chooseApp: break
                }
            }
        }
    }
}
