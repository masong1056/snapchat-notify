import Foundation

public struct WatcherSnapshot {
    public let pid: Int32?
    public let heartbeat: Date?

    public init(checkout: URL) {
        let data = checkout.appendingPathComponent("helper/data")
        let lock = (try? Data(contentsOf: data.appendingPathComponent("watch.lock"))).flatMap {
            try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
        }
        let state = (try? Data(contentsOf: data.appendingPathComponent("monitor-state.json"))).flatMap {
            try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
        }
        pid = (lock?["pid"] as? NSNumber)?.int32Value
        heartbeat = (state?["updated_at"] as? String).flatMap(parseDate)
    }

    public static func waitForRestart(checkout: URL, previous: WatcherSnapshot, started: Date,
                                      timeout: TimeInterval = 45,
                                      pidCheck: (Int32) -> Availability = StateReader.processLiveness) throws {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            let current = WatcherSnapshot(checkout: checkout)
            if let pid = current.pid, pid > 0, pidCheck(pid) == .available,
               let heartbeat = current.heartbeat, heartbeat >= started.addingTimeInterval(-2),
               previous.pid == nil || previous.pid != pid,
               previous.heartbeat == nil || heartbeat > previous.heartbeat! { return }
            Thread.sleep(forTimeInterval: 0.25)
        } while Date() < deadline
        throw ControlError.timedOut("Watcher did not produce a new heartbeat with a live new PID within 45 seconds.")
    }
}
