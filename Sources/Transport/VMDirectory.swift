// Swift implementation of VM lookup and selection from the official Muse
// Gadget SDK (cc3091e), muse_api.py and service.py. Copyright Meta Platforms,
// Inc. and affiliates. Apache-2.0. The advertised URL never receives credentials.
import Foundation

struct MuseVM: Decodable, Sendable {
    let vmId: String
    let vmURL: String
    let vmToken: String
    let vmName: String
    let isDefault: Bool

    private enum CodingKeys: String, CodingKey {
        case id = "vm_id", socket = "vm_ws_url", url = "vm_url", bearer = "vm_auth_token"
        case name = "vm_name", preferred = "default", selected = "is_default"
    }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        func string(_ key: CodingKeys) -> String { (try? box.decode(String.self, forKey: key)) ?? "" }
        let socket = string(.socket)
        vmId = string(.id)
        vmURL = socket.isEmpty ? string(.url) : socket
        vmToken = string(.bearer)
        vmName = string(.name)
        isDefault = (try? box.decode(Bool.self, forKey: .preferred))
            ?? (try? box.decode(Bool.self, forKey: .selected)) ?? false
    }

    /// Parse only well-formed candidate leases. The API can return success
    /// at the HTTP layer and a service error in the body.
    static func available(in data: Data) -> [Self]? {
        guard data.count <= 2_097_152,
              let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = body["vm_list"] as? [Any] else { return nil }
        for key in ["error_title", "backend_error_code"] {
            switch body[key] {
            case nil, is NSNull: continue
            case let value as String where value.isEmpty: continue
            case let value as NSNumber where value == 0: continue
            default: return nil
            }
        }
        let decoder = JSONDecoder()
        return rows.compactMap { entry in
            guard let dictionary = entry as? [String: Any],
                  let bytes = try? JSONSerialization.data(withJSONObject: dictionary),
                  let vm = try? decoder.decode(Self.self, from: bytes),
                  !vm.vmURL.isEmpty, MusePairingRecord.credential(vm.vmToken) else { return nil }
            return vm
        }
    }

    var sessionID: String {
        if !vmId.isEmpty { return vmId }
        guard let scheme = vmURL.range(of: "://") else { return "" }
        let rest = vmURL[scheme.upperBound...]
        guard let dot = rest.firstIndex(of: ".") else { return "" }
        let label = rest[..<dot]
        return label.utf8.allSatisfy { byte in
            (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte) || byte == 45
        } ? String(label) : ""
    }
}

enum MuseVMSelector {
    static func select(from leases: [MuseVM], preferred: String) -> (vm: MuseVM, sessionId: String)? {
        let match = preferred.isEmpty ? nil : leases.first { $0.sessionID == preferred }
        guard let vm = match ?? leases.first(where: \.isDefault) ?? leases.first else { return nil }
        return (vm, vm.sessionID)
    }
}
