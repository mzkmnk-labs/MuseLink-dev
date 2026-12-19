import ActivityKit
import AppIntents
import Foundation

/// Only a time window and a closed set of phases can reach WidgetKit.
struct SessionActivity: ActivityAttributes, Sendable {
    struct ContentState: Codable, Hashable, Sendable {
        let phase: SessionStatus
        let deadline: Date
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
