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
    @Published private(set) var policy: LaunchPolicy<TapTicket.Offer>
    @Published private(set) var entries: [Entry]
    @Published private(set) var importing = false
    @Published var alert: Alert?
    @Published var choosingFile = false {
        didSet { if choosingFile { policy.invalidate() } }
    }

    private let journal = Journal()
    private var pilot: PilotSession?
    private static let preference = "automatic-sessions.v1"

    init() {
        PilotLiveProgress.cleanup()
        let ticket = TapTicket.Offer(ProcessInfo.processInfo.environment[PilotBox.offerKey])
        let linked = PairingVault.load() != nil
        let optedIn = linked && UserDefaults.standard.bool(forKey: Self.preference)
        paired = linked
        automatic = optedIn
        policy = LaunchPolicy(offer: ticket, supported: PilotFeatures.roaming,
                              paired: linked, optedIn: optedIn)
        if ticket != nil { journal.add(Entry(.pilotLaunch)) }
        entries = journal.entries
        journal.changed = { [weak self] in
            guard let self else { return }
            self.entries = self.journal.entries
        }
    }

    func begin() async {
        guard let offer = policy.begin() else { return }
        defer { policy.invalidate() }
        let deadline = ContinuousClock.now + .seconds(8)
        while policy.starting, !Task.isCancelled, .now < deadline,
              Date().timeIntervalSince1970 < offer.until {
            if present(offer) { return }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
        if policy.starting, !Task.isCancelled {
            journal.add(Entry(.pilotBusy))
            alert = .startFailed
        }
    }

    func interruptLaunch() {
        // PilotView observes session lifecycle directly once presented.
        policy.invalidate()
    }

    func foreground() {
        guard pilot == nil else { return }
        paired = PairingVault.load() != nil
        if !paired {
            policy.invalidate()
            automatic = false
        }
    }

    private func present(_ offer: TapTicket.Offer) -> Bool {
        guard pilot == nil, UIApplication.shared.applicationState == .active,
              !importing, !choosingFile, alert == nil,
              automatic, paired, PairingVault.load() != nil,
              let session = PilotSession(target: nil, offer: offer, journal: journal, dismissed: { [weak self] in
                  guard let self else { return }
                  self.pilot = nil
                  self.entries = self.journal.entries
                  self.foreground()
              }), session.present() else { return false }
        pilot = session
        return true
    }

    func setAutomatic(_ value: Bool) {
        guard !value || paired else { return }
        policy.invalidate()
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
        policy.invalidate()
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

    func copySession() {
        guard !latest.isEmpty else { return }
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        let report = journal.report(build: build, system: UIDevice.current.systemVersion)
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: report]], options: [
            .localOnly: true, .expirationDate: Date().addingTimeInterval(300)
        ])
    }
}
