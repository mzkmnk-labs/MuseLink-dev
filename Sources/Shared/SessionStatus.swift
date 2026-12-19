import Foundation

/// The only states exposed by the progress displays.
enum SessionStatus: Int, Codable, Sendable {
    case working = 0, waiting = 1, ended = 7, outOfTime = 8

    var title: String {
        switch self {
        case .working: String(localized: "Working")
        case .waiting: String(localized: "Waiting")
        case .ended: String(localized: "Session ended")
        case .outOfTime: String(localized: "Out of time")
        }
    }

    var active: Bool { self == .working || self == .waiting }

    func displayed(expired: Bool) -> Self {
        active && expired ? .outOfTime : self
    }
}
