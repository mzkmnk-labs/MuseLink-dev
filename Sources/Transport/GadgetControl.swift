// Registration and invocation handling adapted for MuseMouse from the Muse
// Gadget SDK's link_client.py (cc3091e), Copyright Meta Platforms, Inc. and
// affiliates, Apache-2.0. Uses a per-session catalog and replay guard.
import Foundation

/// Register only the tools for this session. Each invocation ID is processed once.
struct GadgetControl {
    enum Event {
        case registered, rejected, unpaired, ignore
        case pilot(String, PilotCommand)
        case reply([String: Any])
    }

    private let roaming: Bool
    let registerID = UUID().uuidString.lowercased()
    private(set) var registered = false
    private var seen = Set<String>()

    init(roaming: Bool) {
        self.roaming = roaming
    }

    func registration(node: String) -> [String: Any] {
        let status: [String: Any] = ["description": "Check whether this link can receive a request.",
                                     "required": [String: Any](), "optional": [String: Any]()]
        let guide: [String: Any] = ["description": "Get this device's usage guide.",
                                    "required": [String: Any](), "optional": [String: Any]()]
        var catalog: [String: Any] = ["device.health": status, "device.guide": guide]
        catalog.merge(PilotControl.catalog(roaming: roaming)) { original, _ in original }
        let parameters: [String: Any] = [
            "node_id": node, "display_name": "MuseMouse iPhone", "version": "1.0.0",
            "platform": "ios", "device_family": "gadget", "model_id": "muselink-iphone",
            "metadata": ["model_name": "MuseMouse iPhone"], "is_wakeup_supported": false,
            "commands_v2": catalog
        ]
        return ["type": "req", "id": registerID, "method": "link.register", "params": parameters]
    }

    mutating func accept(_ message: [String: Any]) -> Event {
        if let event = message["event"] as? String, ["link.unpaired", "node.unpaired"].contains(event) {
            return .unpaired
        }
        guard let id = message["id"] as? String, !id.isEmpty, id.utf8.count <= 256 else { return .ignore }
        if id == registerID, message["method"] == nil, !registered {
            if (message["error"] != nil && !(message["error"] is NSNull)) || message["ok"] as? Bool == false {
                return .rejected
            }
            registered = true
            return .registered
        }
        guard (message["method"] as? String) == "link.invoke" else { return .ignore }
        func fail(_ reason: String) -> Event {
            .reply(["method": "link.result", "id": id, "ok": false, "error": reason])
        }
        func success(_ payload: [String: Any]) -> Event {
            .reply(["method": "link.result", "id": id, "ok": true, "payload": payload])
        }
        guard registered else { return fail("not registered") }
        guard seen.insert(id).inserted else { return fail("duplicate invocation") }
        guard let command = message["command"] as? String else { return fail("missing command") }
        switch command {
        case "device.guide":
            return success(["format": "markdown", "guide": roaming ? PilotControl.roamingGuide : PilotControl.guide])
        case "device.health":
            return success(["can_request": false, "screen_session": true])
        default:
            guard let step = PilotCommand.parse(command, message["params"], roaming: roaming) else {
                return fail("unsupported screen action")
            }
            return .pilot(id, step)
        }
    }
}
