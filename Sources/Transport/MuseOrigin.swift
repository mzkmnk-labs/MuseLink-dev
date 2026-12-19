import Foundation

/// Both origins come from the allowlisted registration. A VM's advertised
/// URL is never a destination for a token, even after a failed upgrade.
enum MuseOrigin {
    static func api(_ record: MusePairingRecord) -> String {
        MuseServerHosts.apiRoot(record.api_url_v2)
    }

    static func gateway(_ record: MusePairingRecord) -> URLComponents {
        var parts = URLComponents()
        parts.scheme = "wss"
        parts.host = MuseServerHosts.noiseHost(record.noise_host)
        return parts
    }
}
