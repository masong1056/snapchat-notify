import Foundation
import Darwin

public protocol BrowserSession {
    func checkDedicatedProfile() throws
    func pageURLs() async throws -> [URL]
    func openWeb() async throws
}

public struct OpenWebController {
    public init() {}
    public func open(using browser: BrowserSession) async throws -> String {
        try browser.checkDedicatedProfile()
        let pages = try await browser.pageURLs()
        if pages.contains(where: Self.isWebPage) { return "Snapchat Web is already open." }
        try browser.checkDedicatedProfile()
        if try await browser.pageURLs().contains(where: Self.isWebPage) { return "Snapchat Web is already open." }
        try await browser.openWeb()
        return "Requested Snapchat Web in the existing dedicated browser."
    }
    private static func isWebPage(_ url: URL) -> Bool {
        guard url.scheme == "https" else { return false }
        if url.host == "web.snapchat.com" { return true }
        return url.host == "www.snapchat.com" && (url.path == "/web" || url.path.hasPrefix("/web/"))
    }
}

private final class BlockRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

public struct LoopbackBrowser: BrowserSession {
    public let client: LaunchctlClient
    public init(client: LaunchctlClient) { self.client = client }

    public func checkDedicatedProfile() throws {
        guard try client.installed(.chrome), try client.loaded(.chrome) else {
            throw ControlError.unavailable("Dedicated Chrome is not running. Start monitoring first.")
        }
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("snap-pids-\(UUID().uuidString)")
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw ControlError.unavailable("Cannot verify the browser process.") }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? output.close(); try? FileManager.default.removeItem(at: temporary) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        process.arguments = ["-nP", "-t", "-iTCP@127.0.0.1:9222", "-sTCP:LISTEN"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw ControlError.unavailable("Cannot inspect the local Chrome listener.") }
        let deadline = Date().addingTimeInterval(5)
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if process.isRunning {
            Darwin.kill(process.processIdentifier, SIGKILL)
            process.waitUntilExit()
            throw ControlError.timedOut("Timed out checking the Chrome listener.")
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let text = try? String(contentsOf: temporary, encoding: .utf8) else {
            throw ControlError.unavailable("Chrome's debugging port is unreachable. Start monitoring first.")
        }
        let pids = text.split(whereSeparator: \.isWhitespace).compactMap { Int32($0) }
        guard pids.count == 1, let pid = pids.first else {
            throw ControlError.unavailable("Cannot uniquely identify the Chrome debugging listener.")
        }
        let profile = try client.chromeProfilePath()
        switch try ChromeListenerIdentity.inspect(pid: pid, profile: profile) {
        case .verified: return
        case .updatedWhileRunning: throw ControlError.unavailable(ChromeListenerIdentity.updatedWhileRunningMessage)
        case .wrongProfile: throw ControlError.unavailable("The debugging listener is not the expected dedicated Chrome profile.")
        case .wrongExecutable: throw ControlError.unavailable("The debugging listener is not the expected Chrome executable.")
        }
    }

    private func request(path: String, method: String) async throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 3
        configuration.timeoutIntervalForResource = 3
        configuration.connectionProxyDictionary = ["HTTPEnable": 0, "HTTPSEnable": 0]
        let session = URLSession(configuration: configuration, delegate: BlockRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        guard let url = URL(string: "http://127.0.0.1:9222\(path)") else { throw ControlError.failed("Invalid local browser request.") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200, data.count <= 1_048_576 else {
                throw ControlError.failed("Chrome did not accept the local request.")
            }
            return data
        } catch let error as ControlError { throw error }
        catch { throw ControlError.unavailable("Chrome's debugging endpoint is unreachable.") }
    }
    public func pageURLs() async throws -> [URL] {
        let data = try await request(path: "/json/list", method: "GET")
        guard let objects = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw ControlError.failed("Chrome returned an invalid target list.")
        }
        return objects.compactMap { object in
            guard object["type"] as? String == "page", let value = object["url"] as? String else { return nil }
            return URL(string: value)
        }
    }
    public func openWeb() async throws {
        _ = try await request(path: "/json/new?https://www.snapchat.com/web", method: "PUT")
    }
}
