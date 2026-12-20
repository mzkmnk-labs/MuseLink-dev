import Foundation

/// No arbitrary text, parameters, bundle IDs or peer data are log fields.
enum Mark: String, Codable, CaseIterable {
    case imported = "M01", badFile = "M02", storageFailed = "M03", forgotten = "M04"
    case lookingUp = "M10", refreshing = "M11", tokenExpired = "M12", noVM = "M13"
    case serviceError = "M14", networkError = "M15", noPairing = "M16"
    case handshake = "M20", handshakeFailed = "M21", denied = "M22"
    case helloSent = "M23", invalidHandshake = "M24", tlsFailure = "M25"
    case socketOffline = "M26", socketTimeout = "M27", upgradeRejected = "M28", rateLimited = "M29"
    case registering = "M30", rejected = "M31", unpaired = "M32", disconnected = "M33"
    case handshakeClosed = "M34", helloReceived = "M35"
    case live = "M00", ended = "M40", timedOut = "M41", backgroundEnded = "M42"
    case pilotFinishRequested = "M43", pilotReplyUnconfirmed = "M44"
    case pilotNoSample = "M45", pilotOneSample = "M46", pilotGeometryChanged = "M47"
    case pilotLargeChange = "M48", pilotNeedsSample = "M49", pilotFinalReview = "M50"
    case refused = "M51"
    case pilotKeyboardQuery = "M52", pilotKeyboardGeometry = "M53", pilotPanelInspection = "M54"
    case pilotInputPanel = "M55", pilotUncoveredKey = "M56", pilotKeyboardVisibility = "M57"
    case pilotKeyboardMoved = "M58", pilotKeyboardOverlap = "M59"
    // A gateway status is evidence of an unreachable VM, not proof of sleep.
    case gateway502 = "M60", gateway503 = "M61", gateway504 = "M62"
    case waking = "M63", wakeAccepted = "M64", wakeUnavailable = "M65"
    case wakeLimited = "M66", wakeFailed = "M67", wakeHeld = "M68"
    case reconnecting = "M69", unreachable = "M70"
    // No image, target, recognized text, coordinate or user request is logged.
    case pilotDone = "U00"
    case pilotLaunch = "U01"
    case pilotLocal = "U02"
    case pilotRemote = "U03"
    case pilotLinked = "U04"
    case pilotReady = "U05"
    case pilotCapture = "U06"
    case pilotFrame = "U07"
    case pilotCheck = "U09"
    case pilotCommit = "U10"
    case pilotChanged = "U11"
    case pilotSent = "U12"
    case pilotEnd = "U13"
    case pilotStopped = "U14"
    case pilotDecision = "U15"
    case pilotPoint = "U16"
    case pilotSwipe = "U17"
    case pilotWaiting = "U18"
    case pilotHandoff = "U19"
    case pilotActivating = "U20"
    case pilotTimeout = "U21"
    case pilotLost = "U22"
    case pilotUnsafe = "U23"
    case pilotStale = "U24"
    case pilotLeft = "U25"
    case pilotInvalid = "U26"
    case pilotNoMatch = "U27"
    case pilotUnchanged = "U28"
    case pilotUnknown = "U29"
    case pilotInterrupted = "U31"
    case pilotBusy = "U32"
    case pilotConnection = "U33"
    case pilotSlow = "U34"
    case pilotRejected = "U35"
    case pilotDirect = "U36"
    case pilotRefreshNear = "U37"
    case pilotRefreshGlobal = "U38"
    case pilotProcessing = "U39"
    case pilotGrace = "U40"
    case pilotVersion = "U41"
    case pilotReturned = "U42"
    case pilotReturnTimeout = "U43"
    case pilotFocusLost = "U44"
    case pilotImageOnly = "U45"
    case pilotOCRTimeout = "U46"
    case pilotDeclined = "U47"
    case pilotInputReturned = "U48"
    case pilotReportedComplete = "U49"
    case pilotReportedUncertain = "U50"
    case pilotTooLittleTime = "U51"
    case pilotFromMuse = "U52"
    case pilotWrongSource = "U53"
    case pilotHorizontal = "U54"
    case pilotReportedDeclined = "U55"
    case pilotNeedsConfirmation = "U56"
    case pilotAutomatic = "U57"
    case pilotMuseReady = "U58"
    case pilotOpen = "U59"
    case pilotType = "U60"
    case pilotAppUnavailable = "U61"
    case pilotNoField = "U62"
    case pilotAppReady = "U63"
    case pilotProcessingExpired = "U64"
    case pilotGraceExpired = "U65"
    case pilotTimeUnavailable = "U66"
    case pilotTimeReported = "U67"
    case pilotOpenForConnection = "U68"
    case pilotOwnerRequired = "U69"
    case pilotElements = "U70"
    case pilotFallback = "U71"
    case pilotPath = "U72"
    case pilotPathStopped = "U73"
    case pilotTypedMatch = "U74"
    case pilotTypedOther = "U75"
    case pilotTypedUnknown = "U76"
    case pilotFieldReady = "U77"
    case pilotFieldPending = "U78"
    case pilotKeyboardMissing = "U79"
    case pilotFieldUnverified = "U80"
    case pilotBeforeOpen = "U81"
    case pilotElementTap = "U82"
    case pilotCoordinateTap = "U83"
    case pilotInputPending = "U84"
    case pilotCollect = "U85"
    case pilotSystemAlert = "U86"
    case pilotAppAlert = "U87"
    case pilotSecureField = "U88"
    case pilotKeyboardMask = "U89"
    case pilotImageFailed = "U90"
    case pilotUnstable = "U91"
    case pilotReduced = "U92"
    case pilotFieldMissing = "U93"
    case pilotFieldAmbiguous = "U94"
    case pilotFieldChanged = "U95"
    case pilotFieldExpired = "U96"
    case pilotPendingSent = "U97"
    case pilotPendingBlocked = "U98"
    case pilotDispatching = "U99"

    var interruptsWait: Bool {
        switch self {
        case .backgroundEnded, .pilotConnection, .pilotLost, .disconnected, .socketOffline, .networkError, .socketTimeout:
            true
        default: false
        }
    }

    var outOfTime: Bool {
        switch self {
        case .pilotTimeout, .pilotTooLittleTime, .backgroundEnded, .pilotReturnTimeout: true
        default: false
        }
    }
}

struct Entry: Codable, Equatable {
    let at: Int64
    let code: Mark
    let ms: Int?
    // Only the launch marker can carry numeric versions. A previous
    // attempt may have run before the app or OS was updated.
    let build: String?
    let system: String?

    init(_ code: Mark, ms: Int? = nil, at: Date = Date(), build: String? = nil, system: String? = nil) {
        self.at = Int64(at.timeIntervalSince1970 * 1000)
        self.code = code
        self.ms = ms
        self.build = code == .pilotLaunch ? Self.version(build) : nil
        self.system = code == .pilotLaunch ? Self.version(system) : nil
    }

    static func version(_ value: String?) -> String? {
        guard let value, value.range(of: #"\A[0-9]{1,12}(\.[0-9]{1,12}){0,3}\z"#, options: .regularExpression) != nil
        else { return nil }
        return value
    }
}

/// Newest first. Elapsed time belongs to the current launch only.
@MainActor final class Journal {
    private let store: UserDefaults
    private static let key = "muse-link.diagnostics.v1"
    private static let pending = "muse-link.pending-pilot.v1"
    private static let interruption = "muse-link.interruption-notice.v1"
    private(set) var entries: [Entry]
    var changed: (() -> Void)?

    init(store: UserDefaults = .standard) {
        self.store = store
        let data = store.data(forKey: Self.key) ?? Data()
        let previous = try? JSONDecoder().decode([Entry].self, from: data)
        entries = Array((previous ?? []).prefix(512))
        if store.bool(forKey: Self.pending) {
            pilotEnded(interruptedWait: true)
            add(Entry(.pilotInterrupted))
        }
    }

    /// A normal launch (including a stale Stop intent) must not consume
    /// the notice. Only the next owner-initiated session does so.
    func pilotStarted() -> Bool {
        let interrupted = store.bool(forKey: Self.interruption)
        store.removeObject(forKey: Self.interruption)
        store.set(true, forKey: Self.pending)
        return interrupted
    }

    func pilotEnded(interruptedWait: Bool = false) {
        if interruptedWait { store.set(true, forKey: Self.interruption) }
        store.removeObject(forKey: Self.pending)
    }

    func add(_ entry: Entry, notify: Bool = true) {
        entries.insert(entry, at: 0)
        if entries.count > 512 { entries.removeLast() }
        if let data = try? JSONEncoder().encode(entries) {
            store.set(data, forKey: Self.key)
        }
        if notify { changed?() }
    }

    func clear() {
        entries = []
        store.removeObject(forKey: Self.key)
        store.removeObject(forKey: Self.interruption)
        changed?()
    }

    var latestSession: [Entry] { session(in: entries[...]) }

    /// A new Runner launch can end in Muse without opening any app. Let
    /// the owner explicitly copy the earlier attempt that involved an app.
    var earlierAttempt: [Entry] {
        guard let launch = entries.firstIndex(where: { $0.code == .pilotLaunch }) else { return [] }
        var older = entries[(launch + 1)...]
        while let start = older.firstIndex(where: { $0.code == .pilotLaunch }) {
            let attempt = session(in: older)
            if attempt.contains(where: { $0.code == .pilotOpen || $0.code == .pilotFrame }) { return attempt }
            older = entries[(start + 1)...]
        }
        return []
    }

    private func session(in entries: ArraySlice<Entry>) -> [Entry] {
        guard let first = entries.firstIndex(where: { [.pilotLaunch, .pilotInterrupted].contains($0.code) })
        else { return [] }
        // A process interruption belongs to the previous session, even
        // though it is reported only when the app starts again.
        if entries[first].code == .pilotInterrupted {
            let prior = entries[first...].firstIndex { $0.code == .pilotLaunch } ?? first
            return Array(entries[first...prior])
        }
        var last = first
        while last > entries.startIndex, let ms = entries[last - 1].ms, ms >= (entries[last].ms ?? 0) { last -= 1 }
        return Array(entries[last...first])
    }

    func report(earlier: Bool = false) -> String {
        let attempt = earlier ? earlierAttempt : latestSession
        let launch = attempt.last(where: { $0.code == .pilotLaunch })
        let build = Entry.version(launch?.build) ?? "?"
        let system = Entry.version(launch?.system) ?? "?"
        var lines = ["MuseMouse / build \(build) / iOS \(system)"]
        #if targetEnvironment(simulator)
        lines[0] += " / simulator"
        #endif
        let date = ISO8601DateFormatter()
        date.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        for entry in attempt.reversed() {
            let timestamp = date.string(from: Date(timeIntervalSince1970: Double(entry.at) / 1000))
            let elapsed = entry.ms.map { " \($0)ms" } ?? ""
            lines.append("\(timestamp) \(entry.code.rawValue)\(elapsed)")
        }
        return lines.joined(separator: "\n")
    }
}
