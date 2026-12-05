/// Resumes a continuation at most once, whichever of several callbacks gets there first.
/// Not locked: touch it from one queue only.
final class ResumeOnce<Value: Sendable>: @unchecked Sendable {
    private var continuation: CheckedContinuation<Value, Error>?

    init(_ continuation: CheckedContinuation<Value, Error>) {
        self.continuation = continuation
    }

    func callAsFunction(_ result: Result<Value, Error>) {
        continuation?.resume(with: result)
        continuation = nil
    }
}
