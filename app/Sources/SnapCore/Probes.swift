import Foundation
import Darwin

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

public struct Probes {
    public init() {}

    private func launchctl(_ arguments: [String]) -> Availability {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return .unknown }
        let deadline = Date().addingTimeInterval(2)
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        if process.isRunning {
            Darwin.kill(process.processIdentifier, SIGKILL)
            process.waitUntilExit()
            return .unknown
        }
        process.waitUntilExit()
        return process.terminationStatus == 0 ? .available : .unavailable
    }

    public func agents() -> AgentStates {
        let domain = "gui/\(getuid())"
        guard launchctl(["print", domain]) == .available else {
            return AgentStates(chrome: .unknown, watcher: .unknown)
        }
        return AgentStates(
            chrome: launchctl(["print", "\(domain)/com.snapchat-notify.chrome"]),
            watcher: launchctl(["print", "\(domain)/com.snapchat-notify.watcher"])
        )
    }

    public func endpoint() async -> Availability {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 2
        configuration.timeoutIntervalForResource = 2
        configuration.connectionProxyDictionary = ["HTTPEnable": 0, "HTTPSEnable": 0]
        let session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let url = URL(string: "http://127.0.0.1:9222/json/version")!
        do {
            let (data, response) = try await session.data(from: url)
            guard let response = response as? HTTPURLResponse, response.statusCode == 200,
                  data.count <= 65536,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let value = json["webSocketDebuggerUrl"] as? String,
                  let parts = URLComponents(string: value),
                  parts.scheme == "ws", parts.host == "127.0.0.1", parts.port == 9222,
                  parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
                  parts.path.hasPrefix("/devtools/browser/") else { return .unknown }
            return .available
        } catch { return .unavailable }
    }
}
