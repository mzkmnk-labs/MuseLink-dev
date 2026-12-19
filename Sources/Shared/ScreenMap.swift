import Foundation

/// The only accessibility data allowed on the wire. No raw identifier,
/// value, hint, traits, view hierarchy or coordinates outside the mask.
struct PilotElement: Codable, Equatable, Sendable {
    enum Role: String, Codable, Sendable { case button, tab, field, link, toggle, cell }
    let id: Int
    let role: Role
    let label: String
    let center: PilotPoint

    static func normalized(_ value: String) -> String {
        value.folding(options: [.widthInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func allowedLabel(_ value: String) -> Bool {
        guard (1...120).contains(value.utf8.count), !normalized(value).isEmpty,
              !value.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.contains($0) || $0.properties.isBidiControl
              }) else { return false }
        // Avoid turning the tree into a second source of contact data or codes.
        return !value.contains("@") && !value.contains("://") &&
            !value.contains("••") && value.filter(\.isNumber).count < 6
    }

    static func allowed(_ items: [Self]) -> Bool {
        items.count <= 32 && Set(items.map(\.id)).count == items.count &&
            items.allSatisfy { (1...1_000_000).contains($0.id) && $0.center.visible && allowedLabel($0.label) }
    }

    var payload: [String: Any] {
        ["id": id, "role": role.rawValue, "label": label, "x": center.x, "y": center.y]
    }
}

/// Ephemeral local indexing. A role and identifier (or unique label) keep a
/// number across layout changes. Never assign a moved duplicate by guesswork.
struct PilotElementIndex {
    struct Sample: Equatable {
        let role: PilotElement.Role
        let label: String
        let center: PilotPoint
        let identity: Int?
    }

    private struct Key: Hashable {
        let app: String
        let role: PilotElement.Role
        let identity: Int?
        let label: String

        init(_ item: Sample, app: String) {
            self.app = app
            role = item.role
            // A SwiftUI tab can acquire a new generated identifier on a
            // clock tick even when its name, role and frame are unchanged.
            // Use its unique tab name. Duplicate names are omitted below,
            // and the Runner still compares the full element before a tap.
            identity = item.role == .tab ? nil : item.identity
            label = identity == nil ? PilotElement.normalized(item.label) : ""
        }
    }

    private var previous: [Key: Int] = [:]
    private var next = 1

    mutating func elements(_ samples: [Sample], app: String) -> [PilotElement] {
        // Keep session-local identities bounded, even for very long lists.
        if previous.count > 1024 { previous.removeAll(keepingCapacity: true) }
        let visible = samples.filter { $0.center.visible && PilotElement.allowedLabel($0.label) }
        let counts = Dictionary(grouping: visible) { Key($0, app: app) }
        var result = [PilotElement]()
        for sample in visible {
            let key = Key(sample, app: app)
            guard counts[key]?.count == 1 else { continue }
            if previous[key] == nil {
                previous[key] = next
                next += 1
            }
            guard let number = previous[key] else { continue }
            result.append(PilotElement(id: number, role: sample.role, label: sample.label, center: sample.center))
            if result.count == 32 { break }
        }
        return result
    }
}

/// Only the comparison leaves the Runner. Neither the field's previous value
/// nor its new value is copied into metadata, logs or the clipboard.
enum PilotReadback: String, Codable, Sendable {
    case matched, different, unavailable

    static func compare(before: String?, after: String?, input: String) -> Self {
        guard let before, let after, !input.isEmpty,
              before.utf8.count <= 4096, after.utf8.count <= 5120 else { return .unavailable }
        guard before != after else { return .different }
        if after == input || after == before + input { return .matched }
        // Allow a selection or insertion in the middle of ordinary text.
        for match in after.ranges(of: input) {
            let prefix = after[..<match.lowerBound]
            let suffix = after[match.upperBound...]
            if prefix.count + suffix.count <= before.count && before.hasPrefix(prefix) && before.hasSuffix(suffix) {
                return .matched
            }
        }
        return .different
    }
}

/// Short, non-sensitive results. The field identity stays in the Runner.
enum PilotTyping: String, Codable, Sendable {
    case ready, waiting = "refresh_once", noKeyboard = "keyboard_missing", unavailable = "field_unverified"
}

struct PilotDetails: Codable, Equatable, Sendable {
    var elements: [PilotElement] = []
    var typed: PilotReadback?
    var typing: PilotTyping?
    // Diagnostic hints for the local host, excluded from the SDK payload.
    var fieldIssue: PilotFieldIssue?
    var reduced: Bool?
    // Only a complete review without an editing surface may authorize
    // short OCR hints. Local matching is independent of publication.
    var allowHints = false
    // These exclusions stay on the local wire. Duplicate or ambiguous
    // labels must not become eligible through a partial OCR result.
    var ambiguous: [String] = []
    var disableNames = false

    mutating func excludeDuplicates(in samples: [PilotElementIndex.Sample]) {
        let labels = samples.map { PilotElement.normalized($0.label) }
        let duplicates = Dictionary(grouping: labels, by: { $0 }).filter { $0.value.count > 1 }
        disableNames = duplicates.count > 32
        ambiguous = disableNames ? [] : duplicates.keys.sorted()
    }
}

struct PilotDelta {
    let reset: Bool
    let changes: [PilotElement]
    let removed: [Int]

    init(current: [PilotElement], previous: [PilotElement]?) {
        reset = previous == nil
        let old = previous ?? []
        changes = current.filter { !old.contains($0) }
        let ids = Set(current.map(\.id))
        removed = old.map(\.id).filter { !ids.contains($0) }
    }
}

/// A path is a one-call optimization for visible names, never stored for
/// future playback. Each step needs a new image and the same input checks.
struct PilotPath: Equatable {
    let labels: [String]

    init?(_ raw: String) {
        guard (1...2500).contains(raw.utf8.count) else { return nil }
        let list = raw.components(separatedBy: "→").map { $0.trimmingCharacters(in: .whitespaces) }
        guard (1...20).contains(list.count), list.allSatisfy(PilotElement.allowedLabel) else { return nil }
        labels = list
    }
}

struct PilotPathResult {
    enum Reason: String {
        case complete, ambiguous, missing, unchanged, stale, time, manual
    }
    let completed: Int
    let reason: Reason
}
