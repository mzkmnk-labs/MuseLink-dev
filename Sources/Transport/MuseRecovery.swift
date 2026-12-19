// Based on the Muse Gadget SDK's link_client.py, muse_api.py and service.py
// (cc3091e). Copyright Meta Platforms, Inc. and affiliates, Apache-2.0.
// Modified for MuseMouse to recover a single foreground-initiated connection.
import Foundation

enum MuseUpgrade {
    static func failure(status: Int?, error: Error) -> Mark {
        switch status {
        case 401, 403: return .denied
        case 429: return .rateLimited
        case 502: return .gateway502
        case 503: return .gateway503
        case 504: return .gateway504
        case nil, 101: break
        default: return .upgradeRejected
        }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch URLError.Code(rawValue: ns.code) {
            case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected,
                 .clientCertificateRequired, .appTransportSecurityRequiresSecureConnection: return .tlsFailure
            case .timedOut: return .socketTimeout
            case .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost, .notConnectedToInternet,
                 .dataNotAllowed, .internationalRoamingOff: return .socketOffline
            case .networkConnectionLost: return .handshakeClosed
            default: break
            }
        }
        if status == 101 || (ns.domain == NSPOSIXErrorDomain && [ECONNRESET, EPIPE, ENOTCONN].contains(Int32(clamping: ns.code))) {
            return .handshakeClosed
        }
        return .handshakeFailed
    }

    // Only the opening gateway's three routing errors qualify for a wake.
    // Delays are bounded by the caller's existing session deadline as well.
    static func delay(_ reason: Mark, retries: Int, minimum: TimeInterval?) -> TimeInterval? {
        let seconds: TimeInterval
        switch reason {
        case .gateway502, .gateway503, .gateway504:
            guard (0...2).contains(retries) else { return nil }
            seconds = [2.0, 4.0, 8.0][retries]
        case .handshakeClosed, .socketTimeout:
            guard retries == 0 else { return nil }
            seconds = 2
        default: return nil
        }
        return max(seconds, minimum ?? 0)
    }

    /// Retry-After can be a delay or an HTTP date. Use the server's clock
    /// when supplied. Never copy these header values into the journal.
    static func retryAfter(_ response: HTTPURLResponse?, now: Date = Date()) -> TimeInterval? {
        guard let raw = response?.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespaces),
              !raw.isEmpty else { return nil }
        if raw.utf8.allSatisfy({ (48...57).contains($0) }) {
            return min(Double(raw) ?? 86400, 86400)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        func date(_ value: String?) -> Date? {
            guard let value, value.utf8.count < 100 else { return nil }
            for format in ["EEE, dd MMM yyyy HH:mm:ss z", "EEEE, dd-MMM-yy HH:mm:ss z", "EEE MMM d HH:mm:ss yyyy"] {
                formatter.dateFormat = format
                if let result = formatter.date(from: value) { return result }
            }
            return nil
        }
        guard let target = date(raw) else { return nil }
        let base = date(response?.value(forHTTPHeaderField: "Date")) ?? now
        return min(86400, max(0, target.timeIntervalSince(base)))
    }
}

/// Runner launches can restart the host process. Keep the wake cooldown
/// across launches, with no VM, node, account, credential or work to resume.
/// The hold applies only to POST /vm/wake, never to an ordinary connection.
@MainActor struct MuseWakeGate {
    private let defaults: UserDefaults
    private let key = "muse-link.wake-hold.v1"

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func reserve(now: Date = Date()) -> Mark? {
        let hold = defaults.dictionary(forKey: key)
        if let until = hold?["until"] as? Double, until > now.timeIntervalSince1970 {
            switch hold?["reason"] as? String {
            case Mark.wakeUnavailable.rawValue: return .wakeUnavailable
            case Mark.wakeLimited.rawValue: return .wakeLimited
            default: return .wakeHeld
            }
        }
        // Reserve before the network await, including on cancellation.
        save(.wakeHeld, until: now.addingTimeInterval(30), limit: hold?["limit"] as? Double ?? 0)
        return nil
    }

    func finish(_ response: HTTPURLResponse?, now: Date = Date()) -> Mark {
        guard let response else { return .wakeFailed }
        let retry = MuseUpgrade.retryAfter(response, now: now)
        switch response.statusCode {
        case 200...299:
            save(.wakeHeld, until: now.addingTimeInterval(30))
            return .wakeAccepted
        case 401, 403, 404:
            save(.wakeUnavailable, until: now.addingTimeInterval(600))
            return .wakeUnavailable
        case 429,
             503 where retry != nil:
            let previous = defaults.dictionary(forKey: key)?["limit"] as? Double ?? 0
            let limit = min(3600, 2 * max(30, previous))
            save(.wakeLimited, until: now.addingTimeInterval(max(30, retry ?? limit)), limit: limit)
            return .wakeLimited
        default: return .wakeFailed
        }
    }

    private func save(_ reason: Mark, until: Date, limit: Double = 0) {
        defaults.set(["until": until.timeIntervalSince1970, "reason": reason.rawValue, "limit": limit], forKey: key)
    }
}
