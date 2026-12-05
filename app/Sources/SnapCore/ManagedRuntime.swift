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

    public func install(from source: URL, to destination: URL) throws {
        let manifest = try verify(at: source)
        let fm = FileManager.default
        guard !fm.fileExists(atPath: destination.path) else { throw RuntimeError.copy }
        try fm.createDirectory(at: destination, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try fm.createDirectory(at: destination.appendingPathComponent("helper"), withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        for relative in manifest.files.keys.sorted() + ["manifest.json"] {
            let sourceFile = source.appendingPathComponent(relative)
            let target = destination.appendingPathComponent(relative)
            try fm.copyItem(at: sourceFile, to: target)
            try fm.setAttributes([.posixPermissions: relative == "node" ? 0o700 : 0o600], ofItemAtPath: target.path)
            if removexattr(target.path, "com.apple.quarantine", 0) != 0 && errno != ENOATTR {
                throw RuntimeError.quarantine
            }
        }
        _ = try verify(at: destination)
    }
}
