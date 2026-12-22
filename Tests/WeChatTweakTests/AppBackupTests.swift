import Darwin
import Foundation
import Testing
@testable import WeChatTweak

private enum BackupFixture {
    static func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("WeChatTweakBackupTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func app(in directory: URL) throws -> URL {
        let app = directory.appendingPathComponent("WeChat Test.app", isDirectory: true)
        let files = [
            "Contents/Info.plist": "original app metadata",
            "Contents/Resources/wechat.dylib": "original binary",
            "Contents/_CodeSignature/CodeResources": "original resource seal",
            "Contents/MacOS/Helper.app/Contents/MacOS/Helper": "original helper binary",
            "Contents/Frameworks/Test.framework/Versions/A/Test": "original framework binary",
        ]
        for (path, text) in files {
            let file = app.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        let executable = app.appendingPathComponent("Contents/MacOS/Helper.app/Contents/MacOS/Helper")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        try FileManager.default.createSymbolicLink(
            atPath: app.appendingPathComponent("Contents/Frameworks/Test.framework/Versions/Current").path,
            withDestinationPath: "A"
        )
        return app
    }

    static func signature(_ value: Data, at url: URL) throws {
        let result = value.withUnsafeBytes { bytes in
            setxattr(url.path, "com.apple.cs.CodeDirectory", bytes.baseAddress, bytes.count, 0, 0)
        }
        guard result == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    }

    static func signature(at url: URL) throws -> Data {
        let size = getxattr(url.path, "com.apple.cs.CodeDirectory", nil, 0, 0, 0)
        guard size >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        var data = Data(count: size)
        let result = data.withUnsafeMutableBytes { bytes in
            getxattr(url.path, "com.apple.cs.CodeDirectory", bytes.baseAddress, bytes.count, 0, 0)
        }
        guard result == size else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        return data
    }
}

struct AppBackupTests {
    @Test func fullBackupPreservesFilesSignaturesPermissionsAndFrameworkLinks() throws {
        let directory = try BackupFixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = try BackupFixture.app(in: directory)
        let binaryPath = "Contents/Resources/wechat.dylib"
        let signature = Data("non-Mach-O signature metadata".utf8)
        try BackupFixture.signature(signature, at: app.appendingPathComponent(binaryPath))
        let record = try AppBackup.create(app: app, version: "270627")
        #expect(!record.app.path.hasPrefix(app.path + "/"))
        for path in [binaryPath, "Contents/Info.plist", "Contents/_CodeSignature/CodeResources", "Contents/MacOS/Helper.app/Contents/MacOS/Helper", "Contents/Frameworks/Test.framework/Versions/A/Test"] {
            #expect(try Data(contentsOf: record.app.appendingPathComponent(path)) == Data(contentsOf: app.appendingPathComponent(path)))
        }
        #expect(try BackupFixture.signature(at: record.app.appendingPathComponent(binaryPath)) == signature)
        let helper = record.app.appendingPathComponent("Contents/MacOS/Helper.app/Contents/MacOS/Helper")
        #expect(FileManager.default.isExecutableFile(atPath: helper.path))
        let link = record.app.appendingPathComponent("Contents/Frameworks/Test.framework/Versions/Current")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == "A")
        let metadata = try Data(contentsOf: record.directory.appendingPathComponent("backup.json"))
        let fields = try #require(try JSONSerialization.jsonObject(with: metadata) as? [String: Any])
        #expect(fields["originalApp"] as? String == app.path)
        #expect(fields["version"] as? String == "270627")
    }

    @Test func laterBackupsNeverOverwriteAnEarlierSnapshot() throws {
        let directory = try BackupFixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = try BackupFixture.app(in: directory)
        let first = try AppBackup.create(app: app, version: "270627")
        let path = "Contents/Resources/wechat.dylib"
        let original = try Data(contentsOf: first.app.appendingPathComponent(path))
        let changed = Data("subsequent patched binary".utf8)
        try changed.write(to: app.appendingPathComponent(path))
        let second = try AppBackup.create(app: app, version: "270627")
        #expect(first.directory != second.directory)
        #expect(try Data(contentsOf: first.app.appendingPathComponent(path)) == original)
        #expect(try Data(contentsOf: second.app.appendingPathComponent(path)) == changed)
    }

    @Test func failedCopyKeepsSourceAndExistingBackupsUntouched() throws {
        let directory = try BackupFixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = try BackupFixture.app(in: directory)
        let root = directory.appendingPathComponent("Backups", isDirectory: true)
        let first = try AppBackup.create(app: app, version: "270627", directory: root)
        let path = "Contents/Resources/wechat.dylib"
        let original = try Data(contentsOf: app.appendingPathComponent(path))
        #expect(throws: AppBackup.Error.self) {
            try AppBackup.create(app: app, version: "270627", directory: root, copy: { source, destination in
                try FileManager.default.copyItem(at: source, to: destination)
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
            })
        }
        #expect(try Data(contentsOf: app.appendingPathComponent(path)) == original)
        #expect(try Data(contentsOf: first.app.appendingPathComponent(path)) == original)
        let published = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).filter { !$0.lastPathComponent.hasPrefix(".incomplete-") }
        #expect(published.map(\.lastPathComponent) == [first.directory.lastPathComponent])
    }

    @Test func changedBackupContentsFailVerification() throws {
        let directory = try BackupFixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = try BackupFixture.app(in: directory)
        let path = "Contents/Resources/wechat.dylib"
        let original = try Data(contentsOf: app.appendingPathComponent(path))
        #expect(throws: AppBackup.Error.self) {
            try AppBackup.create(app: app, version: "270627", copy: { source, destination in
                try FileManager.default.copyItem(at: source, to: destination)
                try Data("corrupted backup".utf8).write(to: destination.appendingPathComponent(path))
            })
        }
        #expect(try Data(contentsOf: app.appendingPathComponent(path)) == original)
    }

    @Test func missingSignatureAttributesFailVerification() throws {
        let directory = try BackupFixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = try BackupFixture.app(in: directory)
        let path = "Contents/Resources/wechat.dylib"
        let signature = Data("signature must survive copying".utf8)
        try BackupFixture.signature(signature, at: app.appendingPathComponent(path))
        #expect(throws: AppBackup.Error.self) {
            try AppBackup.create(app: app, version: "270627", copy: { source, destination in
                try FileManager.default.copyItem(at: source, to: destination)
                let result = removexattr(destination.appendingPathComponent(path).path, "com.apple.cs.CodeDirectory", 0)
                guard result == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            })
        }
        #expect(try BackupFixture.signature(at: app.appendingPathComponent(path)) == signature)
    }

    @Test func backupInsideSourceAppIsRejected() throws {
        let directory = try BackupFixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = try BackupFixture.app(in: directory)
        let root = app.appendingPathComponent("Backups", isDirectory: true)
        #expect(throws: AppBackup.Error.self) { try AppBackup.create(app: app, version: "270627", directory: root) }
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @Test func externalSymlinksAreCopiedAsLinksNotFollowed() throws {
        let directory = try BackupFixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = try BackupFixture.app(in: directory)
        let external = directory.appendingPathComponent("outside.txt")
        try Data("outside app; not part of backup".utf8).write(to: external)
        let relative = "Contents/Resources/external-link"
        try FileManager.default.createSymbolicLink(at: app.appendingPathComponent(relative), withDestinationURL: external)
        let record = try AppBackup.create(app: app, version: "270627")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: record.app.appendingPathComponent(relative).path) == external.path)
        #expect(!FileManager.default.fileExists(atPath: record.app.appendingPathComponent("outside.txt").path))
    }
}
