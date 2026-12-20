import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor final class LinkModel: ObservableObject {
    enum Alert: Int, Identifiable {
        case optIn, forget, clear, badFile, storageFailed, startFailed
        var id: Int { rawValue }
    }

    @Published private(set) var paired: Bool
    @Published private(set) var automatic: Bool
    @Published private(set) var policy: LaunchPolicy
    @Published private(set) var entries: [Entry]
    @Published private(set) var importing = false
    @Published var alert: Alert?
    @Published var choosingFile = false

    private let journal = Journal()
    private var offer: TapTicket.Offer?
    private var pilot: PilotSession?
    private var didStart = false
    private static let preference = "automatic-sessions.v1"

    init() {
        let ticket = TapTicket.Offer(ProcessInfo.processInfo.environment[PilotBox.offerKey])
        // Record receipt before activity cleanup and Keychain access. The
        // offer alone cannot opt the owner in or start a session.
        if ticket != nil {
            let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
            journal.add(Entry(.pilotLaunch, build: build, system: UIDevice.current.systemVersion))
        }
        PilotLiveProgress.cleanup()
        let linked = PairingVault.load() != nil
        let optedIn = linked && UserDefaults.standard.bool(forKey: Self.preference)
        offer = ticket
        paired = linked
        automatic = optedIn
        policy = LaunchPolicy(hasOffer: ticket != nil, supported: PilotFeatures.roaming,
                              paired: linked, optedIn: optedIn)
        entries = journal.entries
        journal.changed = { [weak self] in
            guard let self else { return }
            self.entries = self.journal.entries
        }
    }

    func begin() async {
        guard !didStart else { return }
        didStart = true
        let deadline = ContinuousClock.now + .seconds(8)
        while policy.mode == .automatic, .now < deadline {
            if present(target: nil, steps: []) { return }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { break }
        }
        if policy.mode == .automatic {
            policy.fallBack()
            journal.add(Entry(.pilotBusy))
        }
        guard let offer else { return }
        let wait = max(0, offer.until - Date().timeIntervalSince1970)
        try? await Task.sleep(for: .seconds(wait))
        if self.offer != nil { invalidate() }
    }

    func background() {
        invalidate()
        // PilotView observes session lifecycle directly once presented.
    }

    func foreground() {
        guard pilot == nil else { return }
        paired = PairingVault.load() != nil
        if !paired { automatic = false }
    }

    private func invalidate() {
        offer = nil
        policy.consume()
    }

    func start(target: PilotTarget, remote: Bool, instructions: String) {
        guard policy.mode == .manual,
              let steps = remote ? [] : LaunchPolicy.labels(instructions),
              present(target: target, steps: steps) else {
            alert = .startFailed
            return
        }
    }

    private func present(target: PilotTarget?, steps: [String]) -> Bool {
        guard let offer, Date().timeIntervalSince1970 < offer.until, pilot == nil,
              UIApplication.shared.applicationState == .active,
              !importing, !choosingFile, alert == nil,
              target != nil || (policy.mode == .automatic && automatic),
              !steps.isEmpty || (paired && PairingVault.load() != nil),
              let session = PilotSession(target: target, steps: steps, offer: offer,
                                         journal: journal, dismissed: { [weak self] in
                  guard let self else { return }
                  self.pilot = nil
                  self.entries = self.journal.entries
                  self.foreground()
              }), session.present() else { return false }
        invalidate()
        pilot = session
        return true
    }

    func setAutomatic(_ value: Bool) {
        guard !value || paired else { return }
        automatic = value
        UserDefaults.standard.set(value, forKey: Self.preference)
    }

    func forget() {
        guard pilot == nil, !importing else { return }
        setAutomatic(false)
        guard PairingVault.forget() else {
            fail(.storageFailed)
            return
        }
        paired = false
        journal.add(Entry(.forgotten))
    }

    func read(_ url: URL) async {
        guard pilot == nil, !importing else { return }
        importing = true
        defer { importing = false }
        let data = await Task.detached(priority: .userInitiated) { () -> Data? in
            guard url.isFileURL else { return nil }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true, let size = values.fileSize, (1...65536).contains(size),
                  let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            return try? handle.read(upToCount: 65537)
        }.value
        guard let data, let record = MusePairingRecord.validated(data) else {
            fail(.badFile)
            return
        }
        // Replacing a pairing requires a new decision, even on the same phone.
        setAutomatic(false)
        guard PairingVault.store(record) else {
            fail(.storageFailed)
            return
        }
        paired = true
        journal.add(Entry(.imported))
        #if !targetEnvironment(simulator)
        alert = .optIn
        #endif
    }

    func fail(_ mark: Mark) {
        journal.add(Entry(mark))
        alert = mark == .storageFailed ? .storageFailed : .badFile
    }

    var latest: [Entry] { journal.latestSession }
    func clear() { journal.clear() }

    var hasEarlierAttempt: Bool { !journal.earlierAttempt.isEmpty }

    func copySession(earlier: Bool = false) {
        guard earlier ? hasEarlierAttempt : !latest.isEmpty else { return }
        let report = journal.report(earlier: earlier)
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: report]], options: [
            .localOnly: true, .expirationDate: Date().addingTimeInterval(300)
        ])
    }
}
