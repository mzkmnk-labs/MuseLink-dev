/// Only the initial Runner launch can supply an offer. Claim it before
/// awaiting the UI so repeated view tasks cannot start a second session.
struct LaunchPolicy<Offer> {
    private var pending: Offer?
    private(set) var starting = false

    init(offer: Offer?, supported: Bool, paired: Bool, optedIn: Bool) {
        pending = supported && paired && optedIn ? offer : nil
    }

    mutating func begin() -> Offer? {
        guard let offer = pending else { return nil }
        pending = nil
        starting = true
        return offer
    }

    mutating func invalidate() {
        pending = nil
        starting = false
    }
}
