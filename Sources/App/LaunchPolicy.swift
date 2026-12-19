import Foundation

/// The automatic path is decided once, before showing any setup UI. A file
/// import, preference change or later foreground event cannot opt this launch in.
struct LaunchPolicy {
    enum Mode: Equatable { case idle, manual, automatic }
    private(set) var mode: Mode

    init(hasOffer: Bool, supported: Bool, paired: Bool, optedIn: Bool) {
        mode = hasOffer ? (supported && paired && optedIn ? .automatic : .manual) : .idle
    }

    mutating func fallBack() {
        if mode == .automatic { mode = .manual }
    }

    mutating func consume() { mode = .idle }

    static func labels(_ text: String) -> [String]? {
        let labels = text.components(separatedBy: CharacterSet.newlines.union(CharacterSet(charactersIn: "→")))
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard labels.allSatisfy({
            (1...160).contains($0.utf8.count) &&
            !$0.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || $0.properties.isBidiControl })
        }) else { return nil }
        return labels
    }
}
