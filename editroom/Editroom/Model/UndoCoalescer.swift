import Foundation

/// Deterministic 2.5s coalescing guard for continuous UI edits (`EditorModel.live`),
/// keeping rapid drags/slider changes grouped while flushing cleanly on `AgentTurn` boundaries (`I1`).
@MainActor
final class UndoCoalescer {
    let window: TimeInterval
    private(set) var lastEditTimestamp: TimeInterval?

    init(window: TimeInterval = 2.5) {
        self.window = max(0.2, window)
    }

    func shouldCoalesce(at now: TimeInterval = CFAbsoluteTimeGetCurrent()) -> Bool {
        guard let last = lastEditTimestamp else { return false }
        return (now - last) <= window
    }

    /// Records a continuous edit timestamp, returning `true` if it stays within the active coalescing window.
    @discardableResult
    func recordEdit(at now: TimeInterval = CFAbsoluteTimeGetCurrent()) -> Bool {
        let within = shouldCoalesce(at: now)
        lastEditTimestamp = now
        return within
    }

    /// Hard flush boundary invoked when an `AgentTurn` begins/commits or explicit UI step commits.
    func reset() {
        lastEditTimestamp = nil
    }
}
