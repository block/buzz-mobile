import Foundation

/// What native tells Dart about the background refresh in progress.
public enum BackgroundRefreshDelivery: Equatable, Sendable {
    /// Start refreshing. `elapsed` is how long the task has already been
    /// running, which includes time spent waiting for Dart to attach.
    case run(elapsed: TimeInterval)
    /// iOS is ending the task: stop now.
    case expire
}

/// How an expiry found the run.
public enum BackgroundRefreshExpiry: Equatable, Sendable {
    /// No run was in progress.
    case idle
    /// Dart was told to stop, and the run was completed as failed.
    case stoppedDart
    /// Dart never attached, so it never saw the run. The run was completed as
    /// failed. This happens when iOS launches a terminated app for the task
    /// and Dart does not start in the background.
    case neverDelivered
}

/// Hands one iOS background refresh task at a time to Dart, and completes it
/// exactly once.
///
/// iOS may launch the app in the background only for this task, and run the
/// task handler before Dart has started. The coordinator keeps that run until
/// Dart attaches, like `APNsRegistrationBuffer` does for the push token.
///
/// All calls must come from one queue (the main queue in the app). iOS may
/// call the expiration handler on another queue, so hop to it first.
public final class BackgroundRefreshCoordinator {
    private struct Run {
        let startedAt: Date
        let complete: (Bool) -> Void
        var delivered = false
    }

    private let now: () -> Date
    private var run: Run?
    private var deliver: ((BackgroundRefreshDelivery) -> Void)?

    public init(now: @escaping () -> Date = Date.init) {
        self.now = now
    }

    /// Whether a run is waiting for Dart or being refreshed by it.
    public var isRunning: Bool { run != nil }

    /// Whether the run is waiting for Dart to attach.
    public var isWaitingForDart: Bool { run.map { !$0.delivered } ?? false }

    /// Starts a run. `complete` is called exactly once with whether the
    /// refresh succeeded. iOS runs one refresh task at a time, so a run that
    /// starts while another is in progress is completed as failed at once, and
    /// this returns false.
    @discardableResult
    public func begin(complete: @escaping (Bool) -> Void) -> Bool {
        guard run == nil else {
            complete(false)
            return false
        }
        run = Run(startedAt: now(), complete: complete)
        flush()
        return true
    }

    /// Dart is ready to receive deliveries. Replaces an earlier attachment (a
    /// restarted engine), and delivers a run that was waiting.
    public func attach(_ deliver: @escaping (BackgroundRefreshDelivery) -> Void) {
        self.deliver = deliver
        flush()
    }

    /// Dart finished the run. Ignored when the run already ended, such as by
    /// expiry. Returns whether this completed the run.
    @discardableResult
    public func finish(success: Bool) -> Bool {
        guard let run else { return false }
        self.run = nil
        run.complete(success)
        return true
    }

    /// iOS is ending the task. Dart is told to stop if it was running it, and
    /// the run is completed as failed without waiting for Dart's answer.
    @discardableResult
    public func expire() -> BackgroundRefreshExpiry {
        guard let run else { return .idle }
        self.run = nil
        let wasDelivered = run.delivered
        if wasDelivered { deliver?(.expire) }
        run.complete(false)
        return wasDelivered ? .stoppedDart : .neverDelivered
    }

    private func flush() {
        guard var pending = run, !pending.delivered, let deliver else { return }
        pending.delivered = true
        run = pending
        deliver(.run(elapsed: now().timeIntervalSince(pending.startedAt)))
    }
}
