#if !targetEnvironment(simulator)
#error("PilotLab is for a dedicated Simulator only.")
#endif

// This replaces the entire application allowlist in the isolated test build.
// There is no code path to a system app, real account or production binary.
enum PilotTarget: String, Codable {
    case board = "dev.muselink.lab.board"
    static let aliases = [
        "board": PilotTarget.board.rawValue, "writer": "dev.muselink.lab.writer",
        "missing": "dev.muselink.lab.not-installed"
    ]
    static let acceptsBundleIDs = false
    static let hostIdentifier = "dev.muselink.lab"
    static let runnerHost: String? = hostIdentifier
    static let museIdentifier: String? = "dev.muselink.lab.chat"
    var title: String { "Image Lab" }
    var canShare: Bool { true }
}
