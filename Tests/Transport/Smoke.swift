import Foundation

/// Runs entirely in-process. No device, account, Keychain, HTTP request or SDK.
@main
@MainActor
struct TransportSmoke {
    static func main() throws {
        try records()
        try registration(roaming: false)
        try registration(roaming: true)
        try selection()
        recovery()
        print("Verified pairing validation, registration, replay checks and recovery")
    }

    static func records() throws {
        let row = MusePairingRecord(node_id: "fixture", access_token: UUID().uuidString,
                                    refresh_token: UUID().uuidString, username: "discard")
        let data = try JSONEncoder().encode(row)
        guard let clean = MusePairingRecord.validated(data) else { fatalError("Valid record refused") }
        precondition(clean.username.isEmpty)
        precondition(MuseOrigin.api(clean) == "https://api.muse.ai")
        precondition(MuseOrigin.gateway(clean).scheme == "wss")
        precondition(MuseOrigin.gateway(clean).host == "hatch.metaaivm.com")
        let invalid: [String: Any] = [
            "node_id": String(repeating: "x", count: 129), "access_token": "two words",
            "refresh_token": "", "api_url": "https://outside.invalid",
            "api_url_v2": false, "noise_host": "outside.invalid",
            "preferred_vm_id": "bad\nname", "sdk_token": 0
        ]
        for (key, value) in invalid {
            var fields = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            fields[key] = value
            let modified = try JSONSerialization.data(withJSONObject: fields)
            precondition(MusePairingRecord.validated(modified) == nil, "Invalid field accepted: \(key)")
        }
        precondition(MusePairingRecord.validated(Data(repeating: 0, count: 65_537)) == nil)
    }

    static func registration(roaming: Bool) throws {
        var link = GadgetControl(roaming: roaming)
        let message = link.registration(node: "fixture")
        let params = message["params"] as! [String: Any]
        precondition(params["display_name"] as? String == "MuseMouse iPhone")
        precondition((params["metadata"] as? [String: Any])?["model_name"] as? String == "MuseMouse iPhone")
        precondition(params["model_id"] as? String == "muselink-iphone")
        let tools = params["commands_v2"] as! [String: Any]
        var names = Set(["device.health", "device.guide", "phone.screen", "phone.tap", "phone.swipe", "phone.path", "phone.finish"])
        if roaming { names.formUnion(["phone.open", "phone.type"]) }
        precondition(Set(tools.keys) == names)
        let wire = try MuseControlStream.message(message)
        precondition(wire.count <= 64 * 1024)

        func screen(_ id: String) -> [String: Any] {
            ["id": id, "method": "link.invoke", "command": "phone.screen"]
        }
        guard case .reply(let early) = link.accept(screen("early")), early["ok"] as? Bool == false,
              case .registered = link.accept(["id": link.registerID, "ok": true])
        else { fatalError("Incorrect registration boundary") }
        for index in 0..<130 {
            guard case .pilot(_, .screen) = link.accept(screen(String(index)))
            else { fatalError("New invocation rejected") }
        }
        guard case .reply(let replay) = link.accept(screen("0")), replay["ok"] as? Bool == false,
              case .unpaired = link.accept(["event": "link.unpaired"])
        else { fatalError("Replay or unpair handling failed") }
        var rejected = GadgetControl(roaming: roaming)
        guard case .rejected = rejected.accept(["id": rejected.registerID, "error": "unavailable"]),
              !rejected.registered else { fatalError("Registration error ignored") }
    }

    static func selection() throws {
        let list: [[String: Any]] = [
            ["vm_id": "first", "vm_ws_url": "wss://ignored.invalid", "vm_auth_token": "fixture", "default": true],
            ["vm_url": "wss://other.invalid", "vm_auth_token": "fixture"],
            ["vm_id": "bad", "vm_url": "wss://ignored.invalid", "vm_auth_token": ""]
        ]
        let data = try JSONSerialization.data(withJSONObject: ["vm_list": list])
        guard let vms = MuseVM.available(in: data) else { fatalError("Lease list rejected") }
        precondition(vms.count == 2)
        precondition(MuseVMSelector.select(from: vms, preferred: "")?.sessionId == "first")
        precondition(MuseVMSelector.select(from: vms, preferred: "other")?.sessionId == "other")
    }

    static func recovery() {
        let suite = "TransportSmoke." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let gate = MuseWakeGate(defaults: defaults)
        let now = Date()
        precondition(gate.reserve(now: now) == nil)
        precondition(gate.reserve(now: now) == .wakeHeld)
        let rate = HTTPURLResponse(url: URL(string: "https://fixture.invalid")!, statusCode: 429,
                                   httpVersion: nil, headerFields: ["Retry-After": "90"])
        precondition(gate.finish(rate, now: now) == .wakeLimited)
        let restart = MuseWakeGate(defaults: defaults)
        precondition(restart.reserve(now: now.addingTimeInterval(89)) == .wakeLimited)
        precondition(restart.reserve(now: now.addingTimeInterval(91)) == nil)
        precondition(MuseUpgrade.delay(.denied, retries: 0, minimum: nil) == nil)
        precondition(MuseUpgrade.delay(.gateway503, retries: 2, minimum: nil) == 8)
        precondition(MuseUpgrade.delay(.gateway503, retries: 3, minimum: nil) == nil)
    }
}
