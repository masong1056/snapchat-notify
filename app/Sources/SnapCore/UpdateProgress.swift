import Foundation

/// The real stages of a runtime update, in the order the update path actually runs them. Each stage owns a share
/// of the progress bar. The shares are fixed estimates of how much of a typical update each stage takes; inside a
/// stage the position comes from real counts (bytes copied, files verified, health probes made), never a timer.
public enum UpdateStage: Int, CaseIterable, Comparable {
    case checking, preparing, stopping, backingUp, swapping, starting, verifying

    public static func < (lhs: UpdateStage, rhs: UpdateStage) -> Bool { lhs.rawValue < rhs.rawValue }

    public var weight: Double {
        switch self {
        case .checking: return 0.07
        case .preparing: return 0.25
        case .stopping: return 0.12
        case .backingUp: return 0.10
        case .swapping: return 0.06
        case .starting: return 0.12
        case .verifying: return 0.28
        }
    }

    /// Where this stage starts on the bar (the weights of every earlier stage).
    public var offset: Double {
        UpdateStage.allCases.filter { $0 < self }.reduce(0) { $0 + $1.weight }
    }

    public var title: String {
        switch self {
        case .checking: return "Checking the current setup"
        case .preparing: return "Preparing the new helper"
        case .stopping: return "Pausing monitoring"
        case .backingUp: return "Backing up your history"
        case .swapping: return "Installing the new helper"
        case .starting: return "Restarting monitoring"
        case .verifying: return "Verifying that monitoring works"
        }
    }
}

/// Where a failed update stopped and why, in fixed words only (no paths, names or secrets). `recovery` is empty
/// when the automatic restore worked, otherwise the category of what stopped it.
public struct UpdateFailureDetail: Equatable {
    public let stage: String
    public let category: String
    public let recovery: String

    public init(stage: String, category: String, recovery: String = "") {
        self.stage = stage
        self.category = category
        self.recovery = recovery
    }

    /// A short, fixed-vocabulary description of an error. The error's own text is never copied.
    public static func category(of error: Error) -> String {
        if let error = error as? ControlError {
            switch error {
            case .timedOut: return "a system command timed out"
            case .launchd(let operation, let code, let tries):
                return code == 0
                    ? "launchd accepted the request to \(operation) an agent but it stayed loaded (\(tries) tries)"
                    : "launchd refused to \(operation) an agent (launchctl exit code \(code), \(tries) tries)"
            case .unavailable: return "the launch service or agent ownership could not be confirmed"
            case .failed: return "the launch service (launchd) would not do what was asked"
            }
        }
        if let error = error as? MigrationError {
            switch error {
            case .refused: return "a safety check refused to continue"
            case .recovery: return "a recovery safety check stopped it"
            case .failed(let text):
                if text.contains("did not stop") { return "the old processes did not stop in time" }
                if text.contains("swap") { return "swapping the helper files failed" }
                return "an update step failed"
            }
        }
        if error is RuntimeError { return "the helper files could not be verified" }
        if error is HistoryBackupError { return "the history backup step failed" }
        if error is ValidationFailure { return "the configuration check failed" }
        return "a file or command operation failed"
    }

    /// Whether another try, after a short pause, can reasonably succeed (a slow shutdown rather than a refusal).
    public static func isTransient(_ error: Error) -> Bool {
        if error is ControlError { return true }
        if let error = error as? MigrationError, case .failed = error { return true }
        return false
    }

    public var summary: String {
        recovery.isEmpty ? "while \(stage): \(category)" : "while \(stage): \(category); restoring then stopped because \(recovery)"
    }
}

public struct UpdateProgress: Equatable {
    /// 0...1. It only reaches 1 when the update is finished and verified.
    public let fraction: Double
    public let step: String
    public let complete: Bool
}

/// Receives progress from the update path. The position never moves backwards and stays below 100% until
/// `finish()` is called, which only happens after the update has been verified. A rollback therefore leaves the
/// bar where it was and only changes the step text.
public final class UpdateProgressReporter: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (UpdateProgress) -> Void
    private var stage = UpdateStage.checking
    private var fraction = 0.0
    private var step = UpdateStage.checking.title
    private var complete = false
    private var failureDetail: UpdateFailureDetail?

    public init(_ handler: @escaping (UpdateProgress) -> Void = { _ in }) { self.handler = handler }

    public func setHandler(_ handler: @escaping (UpdateProgress) -> Void) {
        lock.withLock { self.handler = handler }
    }

    /// The title of the stage that was running (it is not changed by `note`).
    public var stageTitle: String { lock.withLock { stage.title } }

    public var failure: UpdateFailureDetail? { lock.withLock { failureDetail } }

    public func recordFailure(_ detail: UpdateFailureDetail) { lock.withLock { failureDetail = detail } }

    public var current: UpdateProgress {
        lock.withLock { UpdateProgress(fraction: fraction, step: step, complete: complete) }
    }

    /// `within` is how far through `stage` the real work is, 0...1.
    public func report(_ stage: UpdateStage, _ within: Double, step title: String? = nil) {
        let emit: (UpdateProgress, (UpdateProgress) -> Void)? = lock.withLock {
            guard !complete, stage >= self.stage else { return nil }
            let clamped = min(max(within.isFinite ? within : 0, 0), 1)
            let value = min(stage.offset + stage.weight * clamped, 0.99)
            let name = title ?? stage.title
            let moved = value > fraction || stage > self.stage || name != step
            self.stage = stage
            fraction = max(fraction, value)
            step = name
            return moved ? (UpdateProgress(fraction: fraction, step: step, complete: false), handler) : nil
        }
        if let emit { emit.1(emit.0) }
    }

    /// Progress inside whichever stage is currently running (used by the health probe, which does not know it).
    public func reportInCurrentStage(_ within: Double) {
        let current = lock.withLock { stage }
        report(current, within)
    }

    /// Changes only the text (for example while rolling back); the bar does not move.
    public func note(_ text: String) {
        let emit: (UpdateProgress, (UpdateProgress) -> Void)? = lock.withLock {
            guard !complete, text != step else { return nil }
            step = text
            return (UpdateProgress(fraction: fraction, step: step, complete: false), handler)
        }
        if let emit { emit.1(emit.0) }
    }

    public func finish() {
        let emit: (UpdateProgress, (UpdateProgress) -> Void)? = lock.withLock {
            guard !complete else { return nil }
            complete = true
            fraction = 1
            step = "Update finished"
            return (UpdateProgress(fraction: 1, step: step, complete: true), handler)
        }
        if let emit { emit.1(emit.0) }
    }
}
