/// Reduce network and device errors to non-sensitive events at the session boundary.
enum LinkFailure: Error, Equatable {
    case stopped(Mark)
}
