import Foundation
import Darwin
import CryptoKit

public struct RuntimeManifest: Decodable {
    public let version: Int
    public let nodeVersion: String
    public let bundle: String
    public let files: [String: String]
    public let historySchema: Int?
    public let contactsSchema: Int?
}

public enum RuntimeError: LocalizedError {
    case invalid, copy, quarantine
    public var errorDescription: String? {
        switch self {
        case .invalid: return "The bundled or installed runtime could not be verified."
        case .copy: return "The runtime could not be copied safely."
        case .quarantine: return "Quarantine could not be removed from a copied runtime file."
        }
    }
}

public struct ManagedRuntime {
    public init() {}
    public func verify(at directory: URL) throws -> RuntimeManifest {
        let manifestURL = directory.appendingPathComponent("manifest.json")
        let manifest: RuntimeManifest
        do {
            for path in [directory, directory.appendingPathComponent("helper")] {
                let attrs = try FileManager.default.attributesOfItem(atPath: path.path)
                guard attrs[.type] as? FileAttributeType == .typeDirectory else { throw RuntimeError.invalid }
            }
            let attrs = try FileManager.default.attributesOfItem(atPath: manifestURL.path)
            guard attrs[.type] as? FileAttributeType == .typeRegular else { throw RuntimeError.invalid }
            manifest = try JSONDecoder().decode(RuntimeManifest.self, from: Data(contentsOf: manifestURL))
        } catch { throw RuntimeError.invalid }
        guard manifest.version == 1, manifest.files.count >= 4, manifest.files.count < 100,
              manifest.files["node"] != nil, manifest.files["NODE-LICENSE"] != nil,
              manifest.files["node-version.json"] != nil, manifest.files["helper/cli.js"] != nil,
              manifest.bundle.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else { throw RuntimeError.invalid }
        for (relative, expected) in manifest.files {
            guard relative == "node" || relative == "NODE-LICENSE" || relative == "node-version.json" ||
                    (relative.hasPrefix("helper/") && relative.dropFirst(7).range(of: #"^[a-z0-9-]+\.js$"#, options: .regularExpression) != nil),
                  expected.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else { throw RuntimeError.invalid }
            let file = directory.appendingPathComponent(relative)
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else { throw RuntimeError.invalid }
            let hash = SHA256.hash(data: try Data(contentsOf: file)).map { String(format: "%02x", $0) }.joined()
            guard hash == expected else { throw RuntimeError.invalid }
        }
        return manifest
    }

    /// `progress` receives 0...1 from real work: the source is verified (first tenth), then every file's bytes are
    /// counted as they are copied (the next eight tenths), then the copy is verified (the rest).
    public func install(from source: URL, to destination: URL, progress: ((Double) -> Void)? = nil) throws {
        let manifest = try verify(at: source)
        progress?(0.1)
        let fm = FileManager.default
        guard !fm.fileExists(atPath: destination.path) else { throw RuntimeError.copy }
        try fm.createDirectory(at: destination, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try fm.createDirectory(at: destination.appendingPathComponent("helper"), withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        let names = manifest.files.keys.sorted() + ["manifest.json"]
        let sizes = names.map { name -> Double in
            let size = (try? fm.attributesOfItem(atPath: source.appendingPathComponent(name).path)[.size]) as? NSNumber
            return size?.doubleValue ?? 0
        }
        let total = max(sizes.reduce(0, +), 1)
        var copied = 0.0
        for (index, relative) in names.enumerated() {
            let sourceFile = source.appendingPathComponent(relative)
            let target = destination.appendingPathComponent(relative)
            try fm.copyItem(at: sourceFile, to: target)
            copied += sizes[index]
            progress?(0.1 + 0.8 * copied / total)
            try fm.setAttributes([.posixPermissions: relative == "node" ? 0o700 : 0o600], ofItemAtPath: target.path)
            if removexattr(target.path, "com.apple.quarantine", 0) != 0 && errno != ENOATTR {
                throw RuntimeError.quarantine
            }
        }
        _ = try verify(at: destination)
        progress?(1)
    }
}
