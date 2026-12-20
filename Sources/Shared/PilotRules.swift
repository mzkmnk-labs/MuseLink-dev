import Foundation

/// A feature hint from the owner-launched runner. It cannot replace the
/// ephemeral ticket, consent, encrypted exchange or the runner's own checks.
enum PilotFeatures {
    static let key = "MUSELINK_PILOT_V3"
    static let roamingKey = "MUSELINK_PILOT_V4"
    static let fromMuse = ProcessInfo.processInfo.environment[key] == "1" && PilotTarget.museIdentifier != nil
    static let roaming = fromMuse && ProcessInfo.processInfo.environment[roamingKey] == "1"
}

/// Resolve on both sides of the encrypted wire. Never hand user-supplied
/// URLs, paths or names of system services to XCUIApplication.
enum PilotDestination {
    static var names: String { PilotTarget.aliases.keys.sorted().joined(separator: ", ") }

    private static let terms = [
        "時計": "clock", "計算機": "calculator", "電卓": "calculator", "マップ": "maps", "地図": "maps",
        "天気": "weather", "カレンダー": "calendar", "メモ": "notes", "リマインダー": "reminders",
        "サファリ": "safari", "ファイル": "files", "翻訳": "translate", "株価": "stocks",
        "写真": "photos", "連絡先": "contacts", "メール": "mail", "ミュージック": "music",
        "ブック": "books", "ポッドキャスト": "podcasts", "メッセージ": "messages", "設定": "settings",
        "フリーボード": "freeform", "プレビュー": "preview", "googleマップ": "googlemaps",
        "googlechrome": "chrome", "applemaps": "maps"
    ]

    static func resolve(_ value: String) -> String? {
        guard (1...200).contains(value.utf8.count), !ActionReview.wallet(value) else { return nil }
        let key = value.lowercased().replacingOccurrences(of: " ", with: "")
        if let id = PilotTarget.aliases[terms[key] ?? key] { return id }
        if let app = PilotTarget.aliases.values.first(where: { $0.caseInsensitiveCompare(value) == .orderedSame }) { return app }
        let lower = value.lowercased()
        guard PilotTarget.acceptsBundleIDs,
              !lower.hasPrefix("com.apple."), lower != "com.apple",
              !lower.hasPrefix(PilotTarget.hostIdentifier.lowercased()),
              lower != PilotTarget.museIdentifier?.lowercased(),
              !lower.hasSuffix(".xctrunner"), value.contains("."),
              value.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ component in
                  !component.isEmpty && component.utf8.allSatisfy { byte in
                      (65...90).contains(byte) || (97...122).contains(byte) ||
                          (48...57).contains(byte) || byte == 45
                  }
              }) else { return nil }
        return value
    }
}

struct PilotPoint: Equatable, Codable {
    let x: Int
    let y: Int
    var safe: Bool { (22...978).contains(x) && (80...935).contains(y) }
    // A low caption can identify a tab or text field, never a physical touch.
    var lowerControl: Bool { (22...978).contains(x) && (936...963).contains(y) }
    var visible: Bool { safe || lowerControl }
    var swipeInterior: Bool { (150...850).contains(x) && (150...850).contains(y) }
}

struct PilotWord: Codable, Equatable, Sendable {
    let label: String
    let center: PilotPoint

    // Leave room for the full 120 KiB JPEG and the encrypted envelope.
    // Never truncate the local matches, which could disguise a duplicate.
    static func checked(_ words: [Self]?) -> [Self]? {
        guard let words, words.count <= 144,
              words.allSatisfy({ $0.center.visible && $0.label.utf8.count <= 160 }),
              let data = try? JSONEncoder().encode(words), data.count <= 24 * 1024 else { return nil }
        return words
    }
}

/// Only the need for a label on each step crosses to the runner. The
/// instruction, the names to find and the Muse credentials stay in the host.
enum PilotReading: Codable, Equatable {
    case local([Bool])
    case hints

    func needsText(after inputs: Int) -> Bool {
        guard case .local(let steps) = self, steps.indices.contains(inputs) else { return false }
        return steps[inputs]
    }
}

enum PilotMotion: Equatable, Codable {
    case tap(PilotPoint)
    case type(String)
    case swipeUp, swipeDown
    case swipe(from: PilotPoint, to: PilotPoint)

    // Center and travel are normalized to the current JPEG. No arbitrary
    // drag paths, edge starts, long presses or duration from the caller.
    static func directed(_ direction: String, center: PilotPoint = .init(x: 500, y: 515),
                         distance: Int? = nil) -> Self? {
        let horizontal = direction == "left" || direction == "right"
        let length = distance ?? (horizontal ? 460 : 400)
        guard center.swipeInterior, (100...500).contains(length) else { return nil }
        let a = length / 2, b = length - a
        let first = PilotPoint(x: center.x - (horizontal ? a : 0), y: center.y - (horizontal ? 0 : a))
        let last = PilotPoint(x: center.x + (horizontal ? b : 0), y: center.y + (horizontal ? 0 : b))
        guard first.swipeInterior, last.swipeInterior else { return nil }
        switch direction {
        case "left", "up": return .swipe(from: last, to: first)
        case "right", "down": return .swipe(from: first, to: last)
        default: return nil
        }
    }

    // Rechecked independently after decoding on the runner. Validate both
    // bounds before arithmetic, including for a malformed local peer.
    var valid: Bool {
        switch self {
        case .tap(let point): return point.visible
        case .type(let text):
            // Reject Return, controls and private-use key constants. Keep
            // joiners needed by ordinary multi-scalar characters.
            return (1...1024).contains(text.utf8.count) && text.count <= 256 &&
                text.unicodeScalars.allSatisfy { value in
                    switch value.properties.generalCategory {
                    case .control, .lineSeparator, .paragraphSeparator, .privateUse: return false
                    default: return true
                    }
                }
        case .swipeUp, .swipeDown: return true
        case .swipe(let from, let to):
            guard from.swipeInterior, to.swipeInterior else { return false }
            let dx = abs(from.x - to.x), dy = abs(from.y - to.y)
            return (dx == 0 || dy == 0) && (100...500).contains(dx + dy)
        }
    }

    var path: (start: PilotPoint, end: PilotPoint)? {
        switch self {
        case .tap(let point):
            let contact = point.lowerControl ? PilotPoint(x: point.x, y: 935) : point
            return (contact, contact)
        case .swipeUp: return (.init(x: 500, y: 715), .init(x: 500, y: 315))
        case .swipeDown: return (.init(x: 500, y: 315), .init(x: 500, y: 715))
        case .swipe(let from, let to): return (from, to)
        case .type: return nil
        }
    }
}

enum PilotCommand: Equatable {
    enum Outcome: String {
        case complete, uncertain, declined, needsConfirmation = "needs_confirmation"
        var beforeScreen: Bool { self == .declined || self == .needsConfirmation }
    }
    case screen
    case open(String?, String)
    case act(String, PilotMotion)
    case element(String, Int)
    case path(String, PilotPath)
    case ownerRequired
    case finish(String?, Outcome? = nil)

    private static func validFrame(_ value: String) -> Bool {
        value.utf8.count == 12 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func parse(_ command: String, _ raw: Any?, roaming: Bool = false) -> Self? {
        if roaming, command == "phone.open", let args = raw as? [String: String],
           let app = args["app"] {
            if ActionReview.wallet(app) { return .ownerRequired }
            guard let id = PilotDestination.resolve(app) else { return nil }
            if args.count == 1 { return .open(nil, id) }
            if args.count == 2, let token = args["frame"], validFrame(token) { return .open(token, id) }
            return nil
        }
        if command == "phone.screen" {
            // The SDK also represents a no-argument invocation with null.
            return raw == nil || raw is NSNull || (raw as? [String: Any])?.isEmpty == true ? .screen : nil
        }
        if command == "phone.finish", let args = raw as? [String: Any], args.count == 1,
           let text = args["outcome"] as? String, let outcome = Outcome(rawValue: text), outcome.beforeScreen {
            return .finish(nil, outcome)
        }
        guard let args = raw as? [String: Any], let token = args["frame"] as? String,
              validFrame(token)
        else { return nil }
        func coordinate(_ raw: Any?) -> Int? {
            if let value = raw as? String, let n = Int(value), String(n) == value { return n }
            guard let value = raw as? NSNumber, String(cString: value.objCType) != "c" else { return nil }
            return Int(exactly: value.doubleValue)
        }
        switch command {
        case "phone.type" where roaming && args.count == 2:
            guard let text = args["text"] as? String, PilotMotion.type(text).valid else { return nil }
            return .act(token, .type(text))
        case "phone.path" where args.count == 2:
            guard let text = args["labels"] as? String, let path = PilotPath(text) else { return nil }
            return .path(token, path)
        case "phone.tap" where args.count == 2:
            guard let number = coordinate(args["element"]), (1...1_000_000).contains(number) else { return nil }
            return .element(token, number)
        case "phone.tap" where args.count == 3:
            guard let x = coordinate(args["x"]), let y = coordinate(args["y"]) else { return nil }
            let point = PilotPoint(x: x, y: y)
            return point.visible ? .act(token, .tap(point)) : nil
        case "phone.swipe":
            guard let direction = args["direction"] as? String else { return nil }
            if args.count == 2 {
                if direction == "up" { return .act(token, .swipeUp) }
                if direction == "down" { return .act(token, .swipeDown) }
            }
            guard args.keys.allSatisfy({ ["frame", "direction", "center_x", "center_y", "distance"].contains($0) })
            else { return nil }
            var center = PilotPoint(x: 500, y: 515)
            if args["center_x"] != nil || args["center_y"] != nil {
                guard let x = coordinate(args["center_x"]), let y = coordinate(args["center_y"]) else { return nil }
                center = PilotPoint(x: x, y: y)
            }
            let distance = coordinate(args["distance"])
            guard args["distance"] == nil || distance != nil,
                  let motion = PilotMotion.directed(direction, center: center, distance: distance) else { return nil }
            return .act(token, motion)
        case "phone.finish" where args.count == 1: return .finish(token)
        case "phone.finish" where args.count == 2:
            guard let value = args["outcome"] as? String, let outcome = Outcome(rawValue: value) else { return nil }
            return .finish(token, outcome)
        default: return nil
        }
    }
}

/// A frame expires on use, timeout, a new observation or a stop. Identity
/// checks are independent from the transport's per-message replay protection.
struct PilotGrant {
    static let lifetime = 180
    static let freshness: TimeInterval = 40
    private(set) var inputs = 0
    private(set) var frames = 0
    private(set) var closed = false
    private(set) var token: String?
    private var observed: TimeInterval = 0
    private var replaced = false
    private var opened = false

    mutating func observe(now: TimeInterval) -> String? {
        guard !closed else { return nil }
        frames += 1
        observed = now
        let value = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased()
        token = value
        return value
    }

    func accepts(_ action: PilotCommand, now: TimeInterval) -> Bool {
        guard !closed else { return false }
        switch action {
        case .screen: return true
        case .path, .element, .ownerRequired:
            // These are host-side requests. The Runner spends only a
            // fresh, concrete, individually prepared action.
            return false
        case .open(let key, let id):
            guard PilotDestination.resolve(id) == id else { return false }
            if frames == 0 { return !opened && key == nil }
            return key != nil && key == token && (0...Self.freshness).contains(now - observed)
        case .finish(let key, let outcome):
            if let key { return token == key }
            return frames == 0 && outcome?.beforeScreen == true
        case .act(let key, let motion):
            return key == token && motion.valid && (0...Self.freshness).contains(now - observed)
        }
    }

    mutating func switchApp(_ key: String?, to id: String, now: TimeInterval) -> Bool {
        guard accepts(.open(key, id), now: now) else { return false }
        opened = true
        token = nil
        replaced = false
        return true
    }

    mutating func spend(_ key: String, _ motion: PilotMotion, now: TimeInterval) -> Bool {
        guard accepts(.act(key, motion), now: now) else { return false }
        token = nil
        inputs += 1
        replaced = false
        return true
    }

    /// Invalidate the decision without charging an input. Even a second
    /// phone.screen cannot renew this allowance until an input is committed.
    mutating func replace(_ key: String, _ motion: PilotMotion, now: TimeInterval) -> String? {
        guard !replaced, accepts(.act(key, motion), now: now) else { return nil }
        replaced = true
        return observe(now: now)
    }

    mutating func stop() {
        token = nil
        closed = true
    }
}

/// Local classifications only. Never attach a system error, element or value.
enum PilotBlock: String, Codable, Error {
    case systemAlert, appAlert, secureField, keyboardMask, image, unstable
}

/// Last evidence available in the current sampling sequence at expiry.
enum PilotOpeningTimeout: String, Codable, CaseIterable, Error {
    case noSample, oneSample, geometryChanged, largeChange, needsConfirmation, finalReview
}

/// Local evidence only. No frames, key labels or input method identifiers.
enum PilotKeyboardIssue: String, Codable, CaseIterable, Error {
    case query, geometry, inspection, panel, uncovered, visibilityChanged, positionChanged, overlap
}

enum PilotFieldIssue: String, Codable, Error {
    case missing, ambiguous, changed, expired
}

enum PilotPacket: Codable, Equatable {
    // A v1 runner always foregrounds MuseMouse. Refuse it before sharing.
    case ready, directReady, select(PilotTarget, PilotReading), capture
    case captureFromMuse, wrongSource
    case automatic, showMuse, museReady, open(String?, String), activating, appReady, appUnavailable, noField
    case preview(String, Data, changed: Bool?, words: [PilotWord]?, canType: Bool? = nil, details: PilotDetails? = nil)
    case refreshed(String, Data, nearInput: Bool, words: [PilotWord]?, details: PilotDetails? = nil)
    case perform(String, PilotMotion, expected: PilotElement? = nil)
    case blocked(PilotBlock, opening: PilotOpeningTimeout? = nil, keyboard: PilotKeyboardIssue? = nil)
    case fieldRejected(PilotFieldIssue), dispatching
    case ownerRequired
    case prepared, commit, inputReturned, cancel, unsafeScreen, changedScreen, leftApp, expired
}
