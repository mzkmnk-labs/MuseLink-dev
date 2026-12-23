import Foundation

/// These fixed identifiers are the only error details that may leave the driver.
enum Failure: String, Error, Sendable, CaseIterable {
    case invalidArguments = "invalid_arguments"
    case storage, alreadyExists = "already_exists", notFound = "not_found"
    case unauthorized, expired, cancelled, busy, denied, approvalTimeout = "approval_timeout"
    case ownerRequired = "owner_required", sessionRequired = "session_required"
    case daemonUnavailable = "daemon_unavailable", network, tlsIdentity = "tls_identity"
    case toolUnavailable = "developer_tools_unavailable", pairingRequired = "pairing_required"
    case selectUSB = "connect_one_usb_iphone", disconnected, wrongVersion = "unsupported_os"
    case developerMode = "developer_mode_required", locked, lockUnknown = "lock_unknown"
    case serviceUnavailable = "service_unavailable", transport, timeout, protocolMismatch = "protocol_mismatch"
    case accessibility, display, capture, hid, pasteboard
    case appNotAllowed = "app_not_allowed", launchRequired = "launch_required", foreground
    case protectedScreen = "protected_screen"
    case mask, unavailable, stale, ambiguous, noFocus = "no_verified_focus"
    case outcomeUnknown = "outcome_unknown", different, unverified
    case tooLarge = "too_large", invalidRequest = "invalid_request"

    static func safe(_ error: any Error) -> Failure {
        if error is CancellationError { return .cancelled }
        return error as? Failure ?? .unavailable
    }
}

enum Route: String, Codable, Sendable { case usb, wifi, offline }

struct LinkStatus: Sendable, Equatable {
    let route: Route
    let generation: UInt64
    let issue: Failure?
}

struct Point: Codable, Hashable, Sendable {
    let x: Double
    let y: Double
}

struct Box: Codable, Hashable, Sendable {
    let x: Double, y: Double, width: Double, height: Double
    var center: Point { .init(x: x + width / 2, y: y + height / 2) }
    var right: Double { x + width }
    var bottom: Double { y + height }

    var valid: Bool {
        [x, y, width, height, right, bottom].allSatisfy { $0.isFinite && abs($0) < 100_000 }
            && width > 0 && height > 0
    }

    func contains(_ p: Point) -> Bool {
        p.x >= x && p.y >= y && p.x < right && p.y < bottom
    }

    func intersects(_ other: Box) -> Bool {
        x < other.right && right > other.x && y < other.bottom && bottom > other.y
    }

    func touchesSegment(from a: Point, to b: Point) -> Bool {
        var start = 0.0
        var end = 1.0
        for (origin, change, minValue, maxValue) in [(a.x, b.x - a.x, x, right), (a.y, b.y - a.y, y, bottom)] {
            if change == 0 {
                if origin < minValue || origin > maxValue { return false }
            } else {
                let first = (minValue - origin) / change
                let last = (maxValue - origin) / change
                start = max(start, min(first, last))
                end = min(end, max(first, last))
            }
        }
        return start <= end
    }
}

/// Native IDs and values are local to one accessibility connection. The client sees
/// only the index of a visible node in one redacted observation.
struct Element: Equatable, Sendable {
    var id: UInt64
    var parent: Int?
    var bounds: Box?
    var role: String
    var label = ""
    var hint = ""
    var identifier = ""
    var value: String?
    var traits: UInt64 = 0
    var visible = true
    var focused = false
    var enabled = true

    var editable: Bool {
        let kind = role.lowercased()
        return kind.contains("textfield") || kind.contains("textview") || kind.contains("searchfield")
            || kind.hasSuffix("searchbar")
    }
    var keyboard: Bool {
        let kind = role.lowercased()
        return kind.contains("keyboard") || kind.contains("inputsetcontainer") || kind.contains("inputsethost")
    }
    var searchable: String { [role, label, identifier, hint, value ?? ""].joined(separator: " ") }
}

struct Tree: Equatable, Sendable {
    let app: String
    let pid: Int32
    let width: Double
    let height: Double
    var nodes: [Element]
    var bounds: Box { .init(x: 0, y: 0, width: width, height: height) }
}

struct Observation: Sendable {
    let tree: Tree
    let image: Data
    let sample: [UInt8]
    let generation: UInt64
    let captured: ContinuousClock.Instant
}

enum Input: Sendable, Equatable {
    case launch(String)
    case tap(Point, UInt64?)
    case swipe(Point, Point, Int)
    case replace(String)
}

enum Command: Sendable, Equatable {
    case status, screen, wait(Int), launch(String, String?)
    case tap(String, Int), point(String, Point), swipe(String, Point, Point, Int), type(String, String)

    var kind: AuditKind {
        switch self {
        case .status: .status
        case .screen: .screen
        case .wait: .wait
        case .launch: .launch
        case .tap, .point: .tap
        case .swipe: .swipe
        case .type: .type
        }
    }
}

enum Risk: String, Equatable, Sendable {
    case send, payment, deletion, unknown
}

enum AuditKind: String, Codable, Sendable {
    case daemon, grant, stop, issue, revoke, status, launch, screen, wait, tap, swipe, type, approval, link
    case usageAssertion = "usage_assertion", axSocket = "ax_socket", hidSocket = "hid_socket"
    case hidHandshake = "hid_handshake", hidServices = "hid_services"
    case axVersion = "ax_version", axSubscribe = "ax_subscribe"
}

enum Verification: String, Sendable { case matched, different, unavailable }

struct Outcome: Sendable {
    var screen: Frame?
    var status: LinkStatus?
    var session: String?
    var remaining: Int?
    var inputPerformed: Bool = false
    var verification: Verification?
}

struct Frame: Sendable {
    let id: String
    let observation: Observation
    let visible: [Int]
}

typealias Check = @Sendable () throws -> Void

/// Drivers must invoke the supplied check immediately before committing. Any
/// error following a commit must be reported as outcomeUnknown, never retried.
protocol Phone: Sendable {
    func status() async -> LinkStatus
    func observe(app: String, check: @escaping Check) async throws -> Observation
    func apply(_ input: Input, expected: Observation?, check: @escaping Check) async throws
    func disconnect() async
}
