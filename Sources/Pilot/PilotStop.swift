/// Foreground loss always revokes control, even during an exchange.
/// This decision is independent of ActivityKit and the progress display.
extension PilotPacket {
    func stopWhileWatching(exchanging: Bool) -> Mark? {
        if self == .leftApp { return .pilotFocusLost }
        return exchanging ? nil : .pilotLost
    }
}

/// Bound once to the display created by this session. Handoff keeps a tap
/// already in flight valid until the session itself finishes.
@MainActor struct ActivityStop {
    let id: String
    private var action: (() -> Void)?

    init(id: String, action: @escaping () -> Void) {
        self.id = id
        self.action = action
    }

    mutating func take(_ activityID: String) -> (() -> Void)? {
        guard activityID == id else { return nil }
        defer { action = nil }
        return action
    }
}
