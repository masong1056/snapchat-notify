import Foundation

public enum FinalizingPhase: Equatable {
    /// The update is running; the screen blocks the app.
    case running
    /// The update finished and was verified.
    case finished
    /// The update did not complete. The app continues with the previous helper; the screen offers Continue.
    case failed
    /// The overall time limit passed while the update was still running. The screen offers Continue; the update
    /// keeps going in the background and the app refuses conflicting actions until it ends.
    case timedOut
}

public struct FinalizingState: Equatable {
    public let phase: FinalizingPhase
    public let fraction: Double
    public let step: String
    public let version: String
    public let message: String
    /// Continue is offered in every phase except `running`.
    public var canContinue: Bool { phase != .running }
}

/// Drives the blocking "Finalizing update" screen. It reuses `AutoRuntimeUpdater` (and so the same backup,
/// validation, swap, health check and rollback as the manual update) and only adds waiting, progress and a
/// guaranteed way out.
public final class FinalizingUpdate: @unchecked Sendable {
    public static let defaultWaitBudget: TimeInterval = 90
    public static let defaultTimeout: TimeInterval = 600

    public let progress: UpdateProgressReporter
    public let version: String
    private let lock = NSLock()
    private var current: FinalizingState
    private var onChange: (FinalizingState) -> Void

    public init(version: String, onChange: @escaping (FinalizingState) -> Void = { _ in }) {
        self.version = version
        self.onChange = onChange
        progress = UpdateProgressReporter()
        current = FinalizingState(phase: .running, fraction: 0, step: UpdateStage.checking.title, version: version, message: "")
        progress.setHandler { [weak self] value in self?.apply(value) }
    }

    public var state: FinalizingState { lock.withLock { current } }

    private func publish(_ change: (FinalizingState) -> FinalizingState?) {
        let emit: (FinalizingState, (FinalizingState) -> Void)? = lock.withLock {
            guard let next = change(current), next != current else { return nil }
            current = next
            return (next, onChange)
        }
        if let emit { emit.1(emit.0) }
    }

    private func apply(_ value: UpdateProgress) {
        publish { old in
            guard old.phase == .running || old.phase == .timedOut else { return nil }
            return FinalizingState(phase: old.phase, fraction: max(old.fraction, value.fraction), step: value.step,
                                   version: old.version, message: old.message)
        }
    }

    /// Called by the app when the overall limit has passed. Only a running update can time out.
    public func timeOut() {
        publish { old in
            guard old.phase == .running else { return nil }
            return FinalizingState(phase: .timedOut, fraction: old.fraction, step: old.step, version: old.version,
                                   message: "This is taking longer than expected. You can continue now; the update keeps finishing in the background, and anything that would conflict with it stays unavailable until it ends.")
        }
    }

    /// Runs the update to a conclusion and returns what the updater decided. Blocks, so call it off the main thread.
    /// While monitoring is merely not healthy yet it waits and tries again, up to `waitBudget`; every other refusal
    /// ends the screen at once and leaves the update to the normal background check.
    @discardableResult
    public func run(updater: AutoRuntimeUpdater, bundled: URL, waitBudget: TimeInterval = FinalizingUpdate.defaultWaitBudget,
                    retryEvery: TimeInterval = 3, now: () -> Date = Date.init,
                    sleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) -> AutoRuntimeReport {
        let started = now()
        var report = updater.evaluate(bundled: bundled)
        while report.outcome == .notReady, report.waitable, now().timeIntervalSince(started) < waitBudget {
            progress.note("Waiting for monitoring to be ready")
            sleep(retryEvery)
            report = updater.evaluate(bundled: bundled)
        }
        conclude(report)
        return report
    }

    private func conclude(_ report: AutoRuntimeReport) {
        var message: String
        let phase: FinalizingPhase
        switch report.outcome {
        case .updated:
            phase = .finished
            message = "Monitoring was restarted by itself. Your settings and sign-in were not changed."
        case .upToDate, .notNeeded:
            phase = .finished
            message = "Nothing needed to change."
        case .notReady:
            phase = .failed
            message = "Monitoring was not ready, so the update was postponed and nothing was changed. The app tries again by itself in the background."
        case .failed(let rolledBack):
            phase = .failed
            message = rolledBack
                ? "The update did not complete, so the previous helper was restored and monitoring continues. Your settings and sign-in were not changed. You can try again from Advanced > Diagnostics > Preview runtime update…."
                : "The update was interrupted. Backups were kept. Use Recover runtime update in Advanced > Diagnostics."
            if !report.detail.isEmpty { message += " It stopped \(report.detail)." }
        }
        publish { old in
            // A bar that reaches 100% means the update is really done; any other ending keeps the real position.
            FinalizingState(phase: phase, fraction: phase == .finished && report.outcome == .updated ? 1 : old.fraction,
                            step: phase == .finished && report.outcome == .updated ? "Update finished" : old.step,
                            version: old.version, message: message)
        }
    }
}
