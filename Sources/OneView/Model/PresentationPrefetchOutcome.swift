/// Exact result of one warm-artifact request. Only `admitted` promises that a
/// matching visible load has something reusable to consume.
enum PresentationPrefetchOutcome: Equatable {
    /// The requested warm artifact passed the process memory budget and can be
    /// reused by a matching visible load.
    case admitted

    /// The preparation lifetime ended before it could publish an artifact.
    case cancelled

    /// Preparation finished without an artifact that the budget could retain.
    case failed
}
