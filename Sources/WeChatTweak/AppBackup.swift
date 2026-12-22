import Darwin
import Foundation

/// A full application snapshot outside the app bundle, created and verified before any
/// patch or re-signing. Every run gets its own directory; existing backups are never reused.
struct AppBackup {
    enum Error: LocalizedError {
        case invalidApp
        case directoryInsideApp
        case verificationFailed(path: String)
        case creationFailed(path: String, reason: String)

        var errorDescription: String? {
            switch self {
            case .invalidApp:
                return "Cannot back up an invalid application directory; no patch was applied"
            case .directoryInsideApp:
                return "Backup directory must be outside the application; no patch was applied"
            case let .verificationFailed(path):
                return "Application backup verification failed at \(path); no patch was applied"
            case let .creationFailed(path, reason):
                return "Could not create a verified application backup: \(reason)\nIncomplete backup: \(path)\nNo patch was applied. Existing backups were not overwritten."
            }
        }
    }

    struct Record {
        let app: URL
        let directory: URL
    }

    private struct Metadata: Encodable {
        let originalApp: String
        let version: String
        let createdAt: Date
    }

    static func create(
        app: URL,
        version: String,
        directory: URL? = nil,
        copy: (URL, URL) throws -> Void = { try FileManager.default.copyItem(at: $0, to: $1) }
    ) throws -> Record {
        let manager = FileManager.default
        let source = app.resolvingSymlinksInPath().standardizedFileURL
        guard try manager.attributesOfItem(atPath: source.path)[.type] as? FileAttributeType == .typeDirectory else {
            throw Error.invalidApp
        }
        let root = (directory ?? source.deletingLastPathComponent().appendingPathComponent(".wechattweak-backups", isDirectory: true))
            .resolvingSymlinksInPath().standardizedFileURL
        guard root.path != source.path, !root.path.hasPrefix(source.path + "/") else {
            throw Error.directoryInsideApp
        }
        let safeVersion = String(version.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") })
        let name = "\(source.deletingPathExtension().lastPathComponent)-\(safeVersion)-\(UUID().uuidString)"
        let pending = root.appendingPathComponent(".incomplete-" + name, isDirectory: true)
        let complete = root.appendingPathComponent(name, isDirectory: true)
        do {
            try manager.createDirectory(at: root, withIntermediateDirectories: true)
            try manager.createDirectory(at: pending, withIntermediateDirectories: false)
            let snapshot = pending.appendingPathComponent(source.lastPathComponent, isDirectory: true)
            try copy(source, snapshot)
            try verify(source: source, snapshot: snapshot)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(Metadata(originalApp: source.path, version: version, createdAt: Date()))
                .write(to: pending.appendingPathComponent("backup.json"), options: .atomic)
            // Publish only a verified copy; moveItem refuses to overwrite an existing directory.
            try manager.moveItem(at: pending, to: complete)
            return Record(app: complete.appendingPathComponent(source.lastPathComponent, isDirectory: true), directory: complete)
        } catch {
            // Keep partial copies visibly incomplete; do not delete or overwrite any backup.
            throw Error.creationFailed(path: pending.path, reason: error.localizedDescription)
        }
    }

    private static func verify(source: URL, snapshot: URL) throws {
        let manager = FileManager.default
        let paths = try entries(in: source)
        guard paths == (try entries(in: snapshot)) else {
            throw Error.verificationFailed(path: "application file list")
        }
        for path in paths {
            let original = path.isEmpty ? source : source.appendingPathComponent(path)
            let copied = path.isEmpty ? snapshot : snapshot.appendingPathComponent(path)
            let before = try manager.attributesOfItem(atPath: original.path)
            let after = try manager.attributesOfItem(atPath: copied.path)
            let type = before[.type] as? FileAttributeType
            guard type == after[.type] as? FileAttributeType else {
                throw Error.verificationFailed(path: path)
            }
            if type == .typeSymbolicLink {
                guard try manager.destinationOfSymbolicLink(atPath: original.path) == manager.destinationOfSymbolicLink(atPath: copied.path) else {
                    throw Error.verificationFailed(path: path)
                }
            } else {
                guard before[.posixPermissions] as? NSNumber == after[.posixPermissions] as? NSNumber else {
                    throw Error.verificationFailed(path: path)
                }
                if type == .typeRegular && !manager.contentsEqual(atPath: original.path, andPath: copied.path) {
                    throw Error.verificationFailed(path: path)
                }
            }
            // Mach-O signatures are checked by the file comparison. Some non-Mach-O code
            // objects (including XPlayer's JSON resource) store signatures in these xattrs.
            guard try signatureAttributes(at: original) == signatureAttributes(at: copied) else {
                throw Error.verificationFailed(path: path + " (signature attributes)")
            }
        }
    }

    private static func entries(in app: URL) throws -> [String] {
        var paths = [""]
        func visit(_ directory: URL, prefix: String) throws {
            let children = try FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]
            )
            for item in children {
                let path = prefix + item.lastPathComponent
                paths.append(path)
                let values = try item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if values.isDirectory == true && values.isSymbolicLink != true {
                    try visit(item, prefix: path + "/")
                }
            }
        }
        try visit(app, prefix: "")
        return paths.sorted()
    }

    private static func signatureAttributes(at url: URL) throws -> [String: Data] {
        let options = XATTR_NOFOLLOW
        let length = url.path.withCString { listxattr($0, nil, 0, options) }
        guard length >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        guard length > 0 else { return [:] }
        var buffer = [CChar](repeating: 0, count: length)
        let count = buffer.withUnsafeMutableBufferPointer { names in
            url.path.withCString { listxattr($0, names.baseAddress, names.count, options) }
        }
        guard count >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let names = buffer.prefix(count).map { UInt8(bitPattern: $0) }.split(separator: 0)
        var result: [String: Data] = [:]
        for bytes in names {
            let name = String(decoding: bytes, as: UTF8.self)
            guard name.hasPrefix("com.apple.cs.") else { continue }
            let size = url.path.withCString { path in
                name.withCString { getxattr(path, $0, nil, 0, 0, options) }
            }
            guard size >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            var value = Data(count: size)
            let read = value.withUnsafeMutableBytes { buffer in
                url.path.withCString { path in
                    name.withCString { getxattr(path, $0, buffer.baseAddress, buffer.count, 0, options) }
                }
            }
            guard read == size else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            result[name] = value
        }
        return result
    }
}
