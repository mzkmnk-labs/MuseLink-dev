import ActivityKit
import AppIntents
import Foundation

/// Only a time window, a closed set of phases and a count can reach WidgetKit.
struct SessionActivity: ActivityAttributes, Sendable {
    enum Phase: Int, Codable, Sendable {
        case connecting, waiting, opening, reading, sending, thinking, checking, ended
    }

    struct ContentState: Codable, Hashable, Sendable {
        let phase: Phase
        let checks: Int
        var backgroundLimit: Date?
    }

    let window: ClosedRange<Date>
}

struct StopSessionIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Stop session"
    static let isDiscoverable = false
    static let supportedModes: IntentModes = .background
    static let allowedExecutionTargets: IntentExecutionTargets = .main

    @Parameter(title: "Session") var activityID: String

    init() {}
    init(activityID: String) { self.activityID = activityID }

    func perform() async throws -> some IntentResult {
        #if MUSELINK_ACTIVITY
        await PilotLiveProgress.stop(activityID: activityID)
        #endif
        return .result()
    }
}
