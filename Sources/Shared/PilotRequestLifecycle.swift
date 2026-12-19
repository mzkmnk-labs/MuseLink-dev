import Foundation

/// Local bookkeeping within an already authorized session. These identities
/// correlate work across suspension points. They never grant access to a device.
struct PilotRequestLifecycle {
    enum Phase {
        case working, returningToMuse, waiting, ended
    }

    struct Request: Equatable {
        private let id = UUID()
    }

    struct Operation: Equatable {
        private let id = UUID()
    }

    /// Keep all references to one observation together so they expire together.
    struct Context: Equatable {
        let frame: String
        let elementNumbers: Set<Int>
        let editorBound: Bool
        let pendingPath: Bool
    }

    enum Result {
        case verified(Context)
        case unverified(Context)
        case unknownInput
    }

    enum Event {
        case beginOperation(Request, frame: String?)
        case result(Operation, Result)
        case returnToMuse(Request)
        case returnedToMuse(Request)
        case beginRequest(Request)
        case finish(Request)
        case stop, lostForeground, disconnect, tick
    }

    private(set) var phase = Phase.working
    private(set) var request = Request()
    private(set) var pending: Operation?
    private(set) var context: Context?
    private(set) var deadline: ContinuousClock.Instant
    private var verified = false
    private var lastEvent: ContinuousClock.Instant

    init(sessionStarted: ContinuousClock.Instant) {
        deadline = sessionStarted + .seconds(PilotGrant.lifetime)
        lastEvent = sessionStarted
    }

    /// Supply the local receipt time, never a timestamp from the result.
    /// A shorter iOS allowance remains binding through return and wait.
    @discardableResult
    mutating func apply(_ event: Event, at now: ContinuousClock.Instant,
                        backgroundDeadline: ContinuousClock.Instant? = nil) -> Bool {
        guard phase != .ended else { return false }
        if let backgroundDeadline { deadline = min(deadline, backgroundDeadline) }
        guard now >= lastEvent, now < deadline else {
            end()
            return false
        }
        lastEvent = now

        switch event {
        case .beginOperation(let owner, let frame):
            guard phase == .working, owner == request, pending == nil,
                  frame == context?.frame else { return false }
            pending = Operation()
            context = nil
            verified = false
        case .result(let operation, let result):
            guard phase == .working, operation == pending else { return false }
            pending = nil
            switch result {
            case .verified(let observation):
                context = observation
                verified = true
            case .unverified(let observation):
                context = observation
            case .unknownInput:
                end()
            }
        case .returnToMuse(let owner):
            guard phase == .working, owner == request, verified, pending == nil else { return false }
            context = nil
            verified = false
            phase = .returningToMuse
        case .returnedToMuse(let owner):
            guard phase == .returningToMuse, owner == request else { return false }
            request = Request()
            phase = .waiting
        case .beginRequest(let owner):
            guard phase == .waiting, owner == request else { return false }
            phase = .working
        case .finish(let owner):
            guard owner == request else { return false }
            end()
        case .stop, .lostForeground, .disconnect:
            end()
        case .tick:
            break
        }
        return true
    }

    private mutating func end() {
        pending = nil
        context = nil
        verified = false
        phase = .ended
    }
}
