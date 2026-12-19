import Foundation

/// A small standalone test executable also runs inside the Simulator.
/// Keep failures actionable without printing objects or local file paths.
private final class Results: @unchecked Sendable {
    private let lock = NSLock()
    private var total = 0
    private var failures: [String] = []

    func record(_ passed: Bool, source: StaticString, line: Int, note: String) {
        lock.withLock {
            total += 1
            if !passed {
                failures.append("\(source) line \(line) \(note)")
            }
        }
    }

    func summary() -> (Int, [String]) {
        lock.withLock { (total, failures) }
    }
}

private let results = Results()

func expect(_ passed: Bool, _ note: String = "", source: StaticString = #fileID, line: Int = #line) {
    results.record(passed, source: source, line: line, note: note)
}

func expectEqual<Value>(_ actual: Value, _ expected: Value, _ note: String = "",
                        source: StaticString = #fileID, line: Int = #line) where Value: Equatable {
    results.record(actual == expected, source: source, line: line, note: note)
}

func finish(_ name: String) {
    let (total, problems) = results.summary()
    print("\(name) · \(total) checks · \(problems.count) failures")
    for location in problems { print(location) }
    if !problems.isEmpty || total == 0 { exit(EXIT_FAILURE) }
}
