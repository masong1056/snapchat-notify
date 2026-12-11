import Foundation
import Darwin

public struct LiveMigrationChecks {
    public let home: URL
    public let runner: CommandRunning
    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser, runner: CommandRunning = ProcessRunner()) {
        self.home = home
        self.runner = runner
    }

    private func endpoint() -> Availability {
        let semaphore = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var result: Availability = .unknown
        Task.detached {
            let value = await Probes().endpoint()
            lock.withLock { result = value }
            semaphore.signal()
        }
        guard semaphore.wait(timeout: .now() + 5) == .success else { return .unknown }
        return lock.withLock { result }
    }
    /// The health check polls once a second for up to 30 seconds; `onAttempt` is told how many probes have been made.
    public static let healthProbeLimit = 30

    public func requireHealthy(_ checkout: URL) throws { try requireHealthy(checkout, onAttempt: nil) }

    public func requireHealthy(_ checkout: URL, onAttempt: ((Int) -> Void)?) throws {
        let deadline = Date().addingTimeInterval(30)
        var attempts = 0
        repeat {
            attempts += 1
            onAttempt?(attempts)
            let client = LaunchctlClient(checkout: checkout, home: home, runner: runner)
            let agents = AgentStates(chrome: try client.loaded(.chrome) ? .available : .unavailable,
                                     watcher: try client.loaded(.watcher) ? .available : .unavailable)
            let state = StateReader().read(checkout: checkout, agents: agents, endpoint: endpoint())
            if state.overall.level == .healthy {
                try LoopbackBrowser(client: client).checkDedicatedProfile()
                return
            }
            Thread.sleep(forTimeInterval: 1)
        } while Date() < deadline
        throw MigrationError.refused("The monitor did not reach a verified healthy state within 30 seconds.")
    }
    static func waitForSetupReadiness(read: () throws -> Status, verify: () throws -> Void,
                                      timeout: TimeInterval = 30, now: () -> Date = Date.init,
                                      sleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) throws {
        let deadline = now().addingTimeInterval(timeout)
        repeat {
            if try read().setupReady {
                try verify()
                return
            }
            sleep(1)
        } while now() < deadline
        throw MigrationError.refused("The monitor did not become ready within 30 seconds. Sign-in and delivery cannot be verified; try again.")
    }

    public func requireSetupReady(_ checkout: URL) throws {
        let client = LaunchctlClient(checkout: checkout, home: home, runner: runner)
        try Self.waitForSetupReadiness(read: {
            let agents = AgentStates(chrome: try client.loaded(.chrome) ? .available : .unavailable,
                                     watcher: try client.loaded(.watcher) ? .available : .unavailable)
            return StateReader().read(checkout: checkout, agents: agents, endpoint: endpoint())
        }, verify: {
            try LoopbackBrowser(client: client).checkDedicatedProfile()
        })
    }
    /// `tolerateUpdatedChrome` is only for the runtime update, which stops this Chrome, starts it again and then
    /// verifies the new process strictly. Every other caller keeps the exact-executable requirement.
    public func captureProcesses(_ source: URL, _ destination: URL) throws -> [Int32] {
        try captureProcesses(source, destination, tolerateUpdatedChrome: false)
    }
    func captureProcesses(_ source: URL, _ destination: URL, tolerateUpdatedChrome: Bool) throws -> [Int32] {
        var pids = [WatcherSnapshot(checkout: source).pid, WatcherSnapshot(checkout: destination).pid]
            .compactMap { $0 }.filter { $0 > 0 && StateReader.processLiveness($0) == .available }
        let (status, output) = try runner.capture("/usr/sbin/lsof", ["-nP", "-t", "-iTCP@127.0.0.1:9222", "-sTCP:LISTEN"], timeout: 20)
        if status == 0 {
            let values = output.split(whereSeparator: \.isWhitespace).compactMap { Int32($0) }
            guard values.count == 1, let pid = values.first else {
                throw MigrationError.refused("Cannot uniquely identify the Chrome listener before stopping.")
            }
            if tolerateUpdatedChrome {
                let profile = try LaunchctlClient(checkout: destination, home: home, runner: runner).chromeProfilePath()
                guard [.verified, .updatedWhileRunning].contains(try ChromeListenerIdentity.inspect(pid: pid, profile: profile)) else {
                    throw MigrationError.refused("The debug port is not owned by the expected Chrome executable.")
                }
            } else {
                var executable = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
                guard proc_pidpath(pid, &executable, UInt32(executable.count)) > 0,
                      String(cString: executable) == ChromeListenerIdentity.executable else {
                    throw MigrationError.refused("The debug port is not owned by the expected Chrome executable.")
                }
            }
            pids.append(pid)
        } else if status != 1 {
            throw MigrationError.refused("Cannot inspect the Chrome listener before stopping.")
        }
        return Array(Set(pids))
    }
    public func verifyStopped(_ pids: [Int32]) throws {
        let deadline = Date().addingTimeInterval(45)
        repeat {
            if pids.allSatisfy({ StateReader.processLiveness($0) == .unavailable }) && endpoint() == .unavailable {
                return
            }
            Thread.sleep(forTimeInterval: 0.25)
        } while Date() < deadline
        throw MigrationError.failed("Prior watcher or Chrome processes did not stop within 45 seconds.")
    }
    public func verifyStarted(_ checkout: URL, _ previous: WatcherSnapshot, _ started: Date) throws {
        try WatcherSnapshot.waitForRestart(checkout: checkout, previous: previous, started: started)
    }
    public func validate(_ node: String, _ helper: URL, _ config: URL) throws {
        _ = try BackendValidator().validate(node: node, checkout: helper.deletingLastPathComponent(), candidate: config,
                                            helperDirectory: helper)
    }
    public func verifyChromeStarted(_ client: LaunchctlClient) throws {
        let deadline = Date().addingTimeInterval(30)
        repeat {
            do { try LoopbackBrowser(client: client).checkDedicatedProfile(); return }
            catch { Thread.sleep(forTimeInterval: 0.5) }
        } while Date() < deadline
        throw MigrationError.failed("The dedicated Chrome profile could not be verified within 30 seconds.")
    }
    public func service() -> MigrationService {
        MigrationService(home: home, runner: runner, captureProcesses: captureProcesses, verifyStopped: verifyStopped,
                         verifyStarted: verifyStarted, validateConfig: validate, requireHealthy: requireHealthy)
    }
    public func runtimeUpdateService(progress: UpdateProgressReporter = UpdateProgressReporter()) -> RuntimeUpdateService {
        RuntimeUpdateService(home: home, runner: runner,
                             captureProcesses: { try captureProcesses($0, $1, tolerateUpdatedChrome: true) },
                             verifyStopped: verifyStopped,
                             verifyStarted: verifyStarted, validateConfig: validate,
                             requireHealthy: { checkout in
                                 // Each real probe moves the bar inside the stage that is running (at most 90% of it;
                                 // the stage only completes when the check passes).
                                 try requireHealthy(checkout, onAttempt: { attempt in
                                     progress.reportInCurrentStage(0.9 * Double(min(attempt, Self.healthProbeLimit)) / Double(Self.healthProbeLimit))
                                 })
                             },
                             progress: progress)
    }
    public func profileSwitchService() -> ProfileSwitchService {
        ProfileSwitchService(home: home, runner: runner, captureProcesses: captureProcesses, verifyStopped: verifyStopped,
                             verifyStarted: verifyStarted, requireHealthy: requireHealthy, requireSetupReady: requireSetupReady,
                             verifyActiveChrome: verifyChromeStarted)
    }
    public func freshSetupService() -> FreshSetupService {
        FreshSetupService(home: home, runner: runner, captureProcesses: captureProcesses, verifyStopped: verifyStopped,
                          verifyStarted: verifyStarted, validateConfig: validate, requireHealthy: requireSetupReady,
                          verifyActiveChrome: verifyChromeStarted)
    }
}
