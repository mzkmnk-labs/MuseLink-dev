// Based on the official Muse Gadget SDK (cc3091e), server_hosts.py,
// config.py and ble_setup.py. Copyright Meta Platforms, Inc. and affiliates.
// Apache-2.0. Swift adaptation with strict import and no custom hosts.
import Foundation

enum MuseServerHosts {
    private static let api = "https://api.muse.ai"
    private static let gateway = "hatch.metaaivm.com"

    static func apiAllowed(_ url: String?) -> Bool {
        switch url {
        case nil, "", api, "https://hatch-api.meta.ai": true
        default: false
        }
    }

    static func noiseAllowed(_ host: String?) -> Bool {
        host == nil || host == "" || host == gateway
    }

    static func apiRoot(_ apiURLv2: String?) -> String {
        guard let url = apiURLv2, !url.isEmpty, apiAllowed(url) else { return api }
        return url
    }

    static func noiseHost(_ saved: String?) -> String { gateway }
}

/// The transfer has the SDK's on-disk field names. Keep the user's name,
/// extra fields and VM lease tokens out of the durable Keychain item.
struct MusePairingRecord: Codable, Sendable {
    var node_id: String
    var access_token: String
    var refresh_token: String
    var username = ""
    var api_url = ""
    var api_url_v2 = ""
    var noise_host = ""
    var preferred_vm_id = ""
    var sdk_token: String?

    static func credential(_ value: String) -> Bool {
        (1...16_384).contains(value.utf8.count) && value.utf8.allSatisfy { (33...126).contains($0) }
    }

    static func validated(_ data: Data) -> Self? {
        guard (1...65_536).contains(data.count),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let node = json["node_id"] as? String, node.utf8.count <= 128, credential(node),
              let access = json["access_token"] as? String, credential(access),
              let refresh = json["refresh_token"] as? String, credential(refresh)
        else { return nil }

        func string(_ key: String) -> String? {
            guard let value = json[key] else { return "" }
            return value as? String
        }
        guard let legacy = string("api_url"), MuseServerHosts.apiAllowed(legacy),
              let api = string("api_url_v2"), MuseServerHosts.apiAllowed(api),
              let gateway = string("noise_host"), MuseServerHosts.noiseAllowed(gateway),
              let preferred = string("preferred_vm_id"),
              preferred.isEmpty || (preferred.utf8.count <= 64 && credential(preferred))
        else { return nil }

        var pairing = Self(node_id: node, access_token: access, refresh_token: refresh,
                           api_url: legacy, api_url_v2: api, noise_host: gateway, preferred_vm_id: preferred)
        if let value = json["sdk_token"], !(value is NSNull) {
            guard let token = value as? String else { return nil }
            if !token.isEmpty {
                guard token.hasPrefix("mgst_"), credential(token) else { return nil }
                pairing.sdk_token = token
            }
        }
        return pairing
    }
}
