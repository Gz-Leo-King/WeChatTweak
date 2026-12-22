//
//  Command.swift
//
//  Created by Sunny Young.
//

import Foundation

struct Command {
    enum Error: LocalizedError {
        case invalidInfoPlist
        case binaryOutsideApp
        case executing(command: String, status: Int32, output: String)
        case modificationFailed(reason: String, backup: URL)

        var errorDescription: String? {
            switch self {
            case .invalidInfoPlist:
                return "Invalid WeChat Info.plist"
            case .binaryOutsideApp:
                return "Target binary resolves outside WeChat.app"
            case let .executing(command, status, output):
                return "\(command) failed (exit \(status)): \(output)"
            case let .modificationFailed(reason, backup):
                return "Application modification failed: \(reason)\nVerified pre-modification backup: \(backup.path)\nRestore this complete app copy to recover its previous binaries and signatures. No automatic restore was performed."
            }
        }
    }

    static func version(app: URL) async throws -> String? {
        let data: Data = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw Error.invalidInfoPlist
        }
        return plist["CFBundleVersion"] as? String
    }

    @discardableResult
    static func patch(app: URL, config: Config, dryRun: Bool = false, backupDirectory: URL? = nil) async throws -> AppBackup.Record? {
        guard !config.targets.isEmpty else { throw Patcher.Error.noArchMatched }
        let root = app.resolvingSymlinksInPath().standardizedFileURL
        let grouped = Dictionary(grouping: config.targets, by: \.binary)
        let plans = try grouped.sorted(by: { $0.key < $1.key }).map { path, targets in
            let binary = root.appendingPathComponent(path).resolvingSymlinksInPath().standardizedFileURL
            guard binary.path.hasPrefix(root.path + "/") else { throw Error.binaryOutsideApp }
            print("Target binary: \(path)")
            return try Patcher.prepare(binary: binary, entries: targets.flatMap { $0.entries })
        }
        guard !dryRun else { return nil }
        print("------ Backup ------")
        let backup = try AppBackup.create(app: root, version: config.version, directory: backupDirectory)
        print("Verified full application backup: \(backup.app.path)")
        print("------ Patch ------")
        do {
            for plan in plans {
                try Patcher.apply(plan)
            }
        } catch {
            throw Error.modificationFailed(reason: error.localizedDescription, backup: backup.app)
        }
        return backup
    }

    static func resign(app: URL, allowAdHocLibraries: Bool = false) async throws {
        // Sign each nested code object first, including dylibs in Resources (which --deep
        // overlooks). Keep sandbox/container/privacy permissions, but do not claim Tencent's
        // restricted signing identity with an ad-hoc signature. Never clear com.apple.cs.* xattrs:
        // XPlayer contains a signed JSON resource and would fail strict verification.
        let profiles = try signingCandidates(in: app).compactMap { url -> (URL, Data?)? in
            let result = try capture(executable: "/usr/bin/codesign", arguments: ["-d", "--entitlements", "-", "--xml", url.path])
            guard result.status == 0 else { return nil }
            return (url, try signingEntitlements(result.stdout, allowAdHocLibraries: allowAdHocLibraries))
        }
        guard profiles.contains(where: { $0.0.standardizedFileURL == app.standardizedFileURL }) else {
            throw Error.invalidInfoPlist
        }
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("WeChatTweak-sign-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        for (index, profile) in profiles.enumerated() {
            let (url, entitlements) = profile
            var arguments = ["--force", "--sign", "-", "--preserve-metadata=identifier,flags,runtime", "--generate-entitlement-der", "--timestamp=none"]
            if let entitlements {
                let file = temporary.appendingPathComponent("\(index).plist")
                try entitlements.write(to: file)
                arguments += ["--entitlements", file.path]
                if ProcessInfo.processInfo.isOperatingSystemAtLeast(.init(majorVersion: 15, minorVersion: 0, patchVersion: 0)) {
                    arguments.append("--force-library-entitlements")
                }
            }
            try execute(executable: "/usr/bin/codesign", arguments: arguments + [url.path])
        }
        try execute(executable: "/usr/bin/codesign", arguments: ["--verify", "--deep", "--strict", app.path])
    }

    static func signingEntitlements(_ data: Data, allowAdHocLibraries: Bool = false) throws -> Data? {
        var plist: [String: Any]
        if data.isEmpty {
            guard allowAdHocLibraries else { return nil }
            plist = [:]
        } else {
            guard let decoded = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
                throw Error.invalidInfoPlist
            }
            plist = decoded
        }
        for key in Array(plist.keys) where key == "com.apple.application-identifier" || key.hasPrefix("com.apple.developer.") {
            plist.removeValue(forKey: key)
        }
        // Never add compatibility permissions silently. This one app-scoped exception
        // requires the explicit CLI flag; unsigned-executable-memory stays unchanged.
        if allowAdHocLibraries {
            plist["com.apple.security.cs.disable-library-validation"] = true
        }
        return try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    }

    private static func signingCandidates(in app: URL) -> [URL] {
        let bundles: Set<String> = ["app", "appex", "framework", "bundle", "plugin", "xpc", "service"]
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        var candidates = [app]
        if let enumerator = FileManager.default.enumerator(at: app, includingPropertiesForKeys: keys) {
            for case let url as URL in enumerator {
                guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isSymbolicLink != true,
                      !url.lastPathComponent.contains(".cstemp") else { continue }
                if values.isDirectory == true && bundles.contains(url.pathExtension.lowercased())
                    || values.isRegularFile == true && (url.pathExtension == "dylib" || FileManager.default.isExecutableFile(atPath: url.path)) {
                    candidates.append(url)
                }
            }
        }
        return candidates.sorted {
            $0.pathComponents.count == $1.pathComponents.count
                ? $0.path < $1.path : $0.pathComponents.count > $1.pathComponents.count
        }
    }

    private static func capture(executable: String, arguments: [String]) throws -> (status: Int32, stdout: Data, stderr: Data) {
        let process = Process()
        let stdout = Pipe()
        let stderr = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        let errors = stderr.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, data, errors)
    }

    private static func execute(executable: String, arguments: [String]) throws {
        let result = try capture(executable: executable, arguments: arguments)
        guard result.status == 0 else {
            throw Error.executing(
                command: executable,
                status: result.status,
                output: String(decoding: result.stdout + result.stderr, as: UTF8.self)
            )
        }
    }
}
