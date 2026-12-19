import Foundation

@main enum HostTests {
    @MainActor static func main() throws {
        for flags in 0..<16 {
            var policy = LaunchPolicy(hasOffer: flags & 1 != 0, supported: flags & 2 != 0,
                                      paired: flags & 4 != 0, optedIn: flags & 8 != 0)
            precondition((policy.mode == .automatic) == (flags == 15))
            precondition((policy.mode == .idle) == (flags & 1 == 0))
            policy.fallBack()
            precondition(policy.mode != .automatic)
            policy.consume()
            policy.fallBack()
            precondition(policy.mode == .idle)
        }
        precondition(LaunchPolicy.labels("  General → Keyboard\n↓") == ["General", "Keyboard", "↓"])
        precondition(LaunchPolicy.labels("一般 → キーボード") == ["一般", "キーボード"])
        for invalid in ["", "a→→b", "→", "a\n\n", "a\u{0000}", "a\u{202e}", String(repeating: "a", count: 161)] {
            precondition(LaunchPolicy.labels(invalid) == nil)
        }
        precondition(LaunchPolicy.labels(Array(repeating: "↑", count: 20).joined(separator: "\n"))?.count == 20)
        precondition(Set(Mark.allCases.map(\.rawValue)).count == Mark.allCases.count)
        for code in Mark.allCases {
            precondition(code.rawValue.range(of: #"^[UM][0-9]{2}$"#, options: .regularExpression) != nil)
        }

        let name = "dev.muselink.test.\(UUID())"
        guard let defaults = UserDefaults(suiteName: name) else { fatalError("Cannot open isolated test suite") }
        defer { defaults.removePersistentDomain(forName: name) }
        let journal = Journal(store: defaults)
        var changed = 0
        journal.changed = { changed += 1 }
        journal.add(Entry(.imported))
        precondition(journal.latestSession.isEmpty)
        journal.add(Entry(.pilotLaunch))
        journal.add(Entry(.pilotLocal, ms: 0), notify: false)
        journal.add(Entry(.pilotDone, ms: 24), notify: false)
        precondition(changed == 2)
        journal.add(Entry(.pilotLaunch))
        journal.add(Entry(.pilotRemote, ms: 0))
        journal.add(Entry(.pilotChanged, ms: 145))
        journal.add(Entry(.pilotEnd, ms: 145))
        journal.add(Entry(.forgotten))

        let restored = Journal(store: defaults)
        precondition(restored.latestSession.map(\.code) == [.pilotEnd, .pilotChanged, .pilotRemote, .pilotLaunch])
        let report = restored.report(build: "1", system: "27.0.1")
        precondition(report.hasPrefix("MuseMouse / build 1 / iOS 27.0.1\n"))
        precondition(report.hasSuffix("U13 145ms"))
        precondition(!report.contains("M04") && !report.contains("U00"))
        let scrubbed = restored.report(build: "private", system: "27\n")
        precondition(scrubbed.hasPrefix("MuseMouse / build ? / iOS ?\n"))
        precondition(!scrubbed.contains("private"))
        let sample = try JSONEncoder().encode(Entry(.pilotType, ms: 1))
        let values = try JSONSerialization.jsonObject(with: sample) as! [String: Any]
        precondition(Set(values.keys) == ["at", "code", "ms"])
        restored.add(Entry(.pilotLaunch))
        precondition(!restored.pilotStarted())
        restored.add(Entry(.pilotFrame, ms: 123))
        let interrupted = Journal(store: defaults)
        precondition(interrupted.latestSession.map(\.code) == [.pilotInterrupted, .pilotFrame, .pilotLaunch])
        let next = Journal(store: defaults)
        precondition(next.entries.filter { $0.code == .pilotInterrupted }.count == 1)
        // Even a cold launch for a stale widget cannot consume the notice.
        precondition(next.pilotStarted())
        next.pilotEnded()
        let clean = Journal(store: defaults)
        precondition(!clean.pilotStarted())
        clean.pilotEnded(interruptedWait: true)
        let waiting = Journal(store: defaults)
        precondition(Mark.disconnected.interruptsWait && Mark.backgroundEnded.interruptsWait)
        precondition(!Mark.pilotStopped.interruptsWait && !Mark.pilotEnd.interruptsWait)
        precondition(waiting.pilotStarted())
        waiting.pilotEnded()
        precondition(!waiting.pilotStarted())
        waiting.pilotEnded(interruptedWait: true)
        waiting.clear()
        precondition(!waiting.pilotStarted())
        waiting.pilotEnded()
        precondition(Mark.pilotTimeout.outOfTime && Mark.backgroundEnded.outOfTime)
        precondition(!Mark.pilotStopped.outOfTime && !Mark.pilotUnknown.outOfTime)
        for _ in 0...512 { next.add(Entry(.badFile), notify: false) }
        precondition(next.entries.count == 512)
        next.clear()
        precondition(Journal(store: defaults).entries.isEmpty)
        print("Launch consent, local steps, log schema, recovery, redaction and retention passed.")
    }
}
