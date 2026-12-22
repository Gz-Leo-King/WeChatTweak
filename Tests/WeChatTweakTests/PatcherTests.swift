import Foundation
import MachO
import Testing
@testable import WeChatTweak

private enum Fixture {
    static let address: UInt64 = 0x100000100
    static let original = Data([0xfd, 0x7b, 0xbf, 0xa9, 0xfd, 0x03, 0x00, 0x91,
                                0xf4, 0x4f, 0x01, 0xa9, 0xf6, 0x57, 0x02, 0xa9])
    static let originalHex = "FD7BBFA9FD030091F44F01A9F65702A9"
    static let patch = Data([0x00, 0x00, 0x80, 0x52, 0xc0, 0x03, 0x5f, 0xd6])

    static func put<T: FixedWidthInteger>(_ value: T, in data: inout Data, at offset: Int, bigEndian: Bool = false) {
        var encoded = bigEndian ? value.bigEndian : value.littleEndian
        withUnsafeBytes(of: &encoded) { bytes in
            data.replaceSubrange(offset..<(offset + bytes.count), with: bytes)
        }
    }

    static func thin(cpu: UInt32 = UInt32(CPU_TYPE_ARM64)) -> Data {
        var data = Data(repeating: 0, count: 512)
        put(UInt32(MH_MAGIC_64), in: &data, at: 0)
        put(cpu, in: &data, at: 4)
        put(UInt32(MH_EXECUTE), in: &data, at: 12)
        put(UInt32(1), in: &data, at: 16)
        put(UInt32(72), in: &data, at: 20)
        put(UInt32(LC_SEGMENT_64), in: &data, at: 32)
        put(UInt32(72), in: &data, at: 36)
        put(UInt64(0x100000000), in: &data, at: 56)
        put(UInt64(4096), in: &data, at: 64)
        put(UInt64(0), in: &data, at: 72)
        put(UInt64(data.count), in: &data, at: 80)
        put(UInt32(5), in: &data, at: 88)
        put(UInt32(5), in: &data, at: 92)
        data.replaceSubrange(256..<272, with: original)
        return data
    }

    static func fat(fat64: Bool, swapped: Bool) -> Data {
        var data = Data(repeating: 0, count: 1536)
        let bigEndian = !swapped
        put(UInt32(fat64 ? FAT_MAGIC_64 : FAT_MAGIC), in: &data, at: 0, bigEndian: bigEndian)
        put(UInt32(2), in: &data, at: 4, bigEndian: bigEndian)
        for (index, cpu) in [UInt32(CPU_TYPE_X86_64), UInt32(CPU_TYPE_ARM64)].enumerated() {
            let offset = 512 + index * 512
            let entry = 8 + index * (fat64 ? 32 : 20)
            put(cpu, in: &data, at: entry, bigEndian: bigEndian)
            if fat64 {
                put(UInt64(offset), in: &data, at: entry + 8, bigEndian: bigEndian)
                put(UInt64(512), in: &data, at: entry + 16, bigEndian: bigEndian)
            } else {
                put(UInt32(offset), in: &data, at: entry + 8, bigEndian: bigEndian)
                put(UInt32(512), in: &data, at: entry + 12, bigEndian: bigEndian)
            }
            data.replaceSubrange(offset..<(offset + 512), with: thin(cpu: cpu))
        }
        return data
    }

    static func entry(address: UInt64 = address, original: String? = originalHex, asm: String = "00008052C0035FD6") -> String {
        """
        {"arch":"arm64","addr":"\(String(address, radix: 16))","asm":"\(asm)"\(original.map { ",\"original\":\"\($0)\"" } ?? "")}
        """
    }

    static func target(binary: String? = nil, entries: [String] = [entry()]) -> String {
        """
        {"identifier":"revoke"\(binary.map { ",\"binary\":\"\($0)\"" } ?? ""),"entries":[\(entries.joined(separator: ","))]}
        """
    }

    static func config(targets: [String] = [target()]) throws -> Config {
        try JSONDecoder().decode(Config.self, from: Data("{\"version\":\"270627\",\"targets\":[\(targets.joined(separator: ","))]}".utf8))
    }

    static func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("WeChatTweakTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }
}

struct PatcherTests {
    @Test func actualPatchAutomaticallyBacksUpBeforeWriting() async throws {
        let directory = try Fixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = directory.appendingPathComponent("WeChat.app", isDirectory: true)
        let path = "Contents/Resources/wechat.dylib"
        let binary = app.appendingPathComponent(path)
        let before = Fixture.thin()
        try Fixture.write(before, to: binary)
        let config = try Fixture.config(targets: [Fixture.target(binary: path)])
        let backup = try #require(try await Command.patch(app: app, config: config))
        #expect(try Data(contentsOf: backup.app.appendingPathComponent(path)) == before)
        #expect(try Data(contentsOf: binary).subdata(in: 256..<264) == Fixture.patch)
        #expect(FileManager.default.fileExists(atPath: backup.directory.appendingPathComponent("backup.json").path))
    }

    @Test func backupFailurePreventsAllPatchWrites() async throws {
        let directory = try Fixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = directory.appendingPathComponent("WeChat.app", isDirectory: true)
        let path = "Contents/Resources/wechat.dylib"
        let binary = app.appendingPathComponent(path)
        let before = Fixture.thin()
        try Fixture.write(before, to: binary)
        let blockedRoot = directory.appendingPathComponent("Backups")
        try Data("existing file must not be overwritten".utf8).write(to: blockedRoot)
        let config = try Fixture.config(targets: [Fixture.target(binary: path)])
        await #expect(throws: AppBackup.Error.self) {
            try await Command.patch(app: app, config: config, backupDirectory: blockedRoot)
        }
        #expect(try Data(contentsOf: binary) == before)
        #expect(try String(contentsOf: blockedRoot, encoding: .utf8) == "existing file must not be overwritten")
    }

    @Test func dryRunDoesNotCreateBackupOrModifyApp() async throws {
        let directory = try Fixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = directory.appendingPathComponent("WeChat.app", isDirectory: true)
        let path = "Contents/Resources/wechat.dylib"
        let binary = app.appendingPathComponent(path)
        let before = Fixture.thin()
        try Fixture.write(before, to: binary)
        let root = directory.appendingPathComponent("Backups", isDirectory: true)
        let config = try Fixture.config(targets: [Fixture.target(binary: path)])
        let backup = try await Command.patch(app: app, config: config, dryRun: true, backupDirectory: root)
        #expect(backup == nil)
        #expect(!FileManager.default.fileExists(atPath: root.path))
        #expect(try Data(contentsOf: binary) == before)
    }

    @Test func repeatedPatchNeverOverwritesTheFirstPreModificationBackup() async throws {
        let directory = try Fixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = directory.appendingPathComponent("WeChat.app", isDirectory: true)
        let path = "Contents/Resources/wechat.dylib"
        let before = Fixture.thin()
        try Fixture.write(before, to: app.appendingPathComponent(path))
        let config = try Fixture.config(targets: [Fixture.target(binary: path)])
        let first = try #require(try await Command.patch(app: app, config: config))
        let second = try #require(try await Command.patch(app: app, config: config))
        #expect(first.directory != second.directory)
        #expect(try Data(contentsOf: first.app.appendingPathComponent(path)) == before)
        #expect(try Data(contentsOf: second.app.appendingPathComponent(path)).subdata(in: 256..<264) == Fixture.patch)
    }

    @Test func libraryCompatibilityChangesOnlyTheExplicitlyAuthorizedControl() throws {
        let input = try PropertyListSerialization.data(fromPropertyList: [
            "com.apple.security.app-sandbox": true,
            "com.apple.security.application-groups": ["5A4RE8SF68.com.tencent.xinWeChat"],
            "com.apple.security.cs.allow-jit": true,
            "com.apple.security.device.camera": true,
        ], format: .xml, options: 0)
        let normal = try #require(try Command.signingEntitlements(input))
        let compatible = try #require(try Command.signingEntitlements(input, allowAdHocLibraries: true))
        var expected = try #require(try PropertyListSerialization.propertyList(from: normal, format: nil) as? [String: Any])
        let actual = try #require(try PropertyListSerialization.propertyList(from: compatible, format: nil) as? [String: Any])
        expected["com.apple.security.cs.disable-library-validation"] = true
        #expect(NSDictionary(dictionary: actual).isEqual(to: expected))
        #expect(actual["com.apple.security.cs.allow-unsigned-executable-memory"] == nil)
        #expect(actual["com.apple.security.app-sandbox"] as? Bool == true)
    }

    @Test func emptySigningProfileNeedsExplicitCompatibilityOptIn() throws {
        #expect(try Command.signingEntitlements(Data()) == nil)
        let output = try #require(try Command.signingEntitlements(Data(), allowAdHocLibraries: true))
        let profile = try #require(try PropertyListSerialization.propertyList(from: output, format: nil) as? [String: Any])
        #expect(profile.count == 1)
        #expect(profile["com.apple.security.cs.disable-library-validation"] as? Bool == true)
    }

    @Test func compatibilityCLIFlagIsOffByDefault() throws {
        let normal = try Tweak.Patch.parse([])
        let compatible = try Tweak.Patch.parse(["--allow-ad-hoc-libraries"])
        #expect(!normal.allowAdHocLibraries)
        #expect(compatible.allowAdHocLibraries)
    }

    @Test func currentConfigProvidesExclusiveRecallModes() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let configs = try await Config.load(url: root.appendingPathComponent("config.json"))
        let current = try #require(configs.first(where: { $0.version == "270627" }))
        #expect(current.selecting(revokeTip: false).targets.map(\.identifier) == ["revoke", "multiInstance"])
        #expect(current.selecting(revokeTip: true).targets.map(\.identifier) == ["revoke-keeptip", "multiInstance"])
        let marker = try #require(current.selecting(revokeTip: true).targets.first?.entries.first(where: { $0.addr == 0x528fb58 }))
        #expect(marker.asm.count == 348)
        #expect(marker.original?.first == Data(repeating: 0, count: 348))
        #expect(current.targets.allSatisfy { $0.binary == "Contents/Resources/wechat.dylib" })
    }

    @Test func signingKeepsSandboxAndPrivacyButDropsRestrictedIdentity() throws {
        let before: [String: Any] = [
            "com.apple.application-identifier": "5A4RE8SF68.com.tencent.xinWeChat",
            "com.apple.developer.team-identifier": "5A4RE8SF68",
            "com.apple.security.app-sandbox": true,
            "com.apple.security.application-groups": ["5A4RE8SF68.com.tencent.xinWeChat"],
            "com.apple.security.device.camera": true,
            "com.apple.security.device.audio-input": true,
            "com.apple.security.cs.allow-jit": true,
        ]
        let input = try PropertyListSerialization.data(fromPropertyList: before, format: .xml, options: 0)
        let output = try #require(try Command.signingEntitlements(input))
        let after = try #require(try PropertyListSerialization.propertyList(from: output, format: nil) as? [String: Any])
        #expect(after["com.apple.application-identifier"] == nil)
        #expect(after["com.apple.developer.team-identifier"] == nil)
        for key in before.keys where key.hasPrefix("com.apple.security.") {
            #expect((after[key] as? NSObject) == (before[key] as? NSObject))
        }
        #expect(after["com.apple.security.cs.disable-library-validation"] == nil)
        #expect(after["com.apple.security.cs.allow-unsigned-executable-memory"] == nil)
    }

    @Test func knownAlternativeFingerprintsPermitModeSwitching() throws {
        let directory = try Fixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let binary = directory.appendingPathComponent("WeChat")
        let before = Fixture.thin()
        try Fixture.write(before, to: binary)
        try Patcher.patch(binary: binary, config: Fixture.config())
        let patchedHex = "00008052C0035FD6" + Fixture.originalHex.dropFirst(16)
        let restoreEntry = """
        {"arch":"arm64","addr":"100000100","asm":"FD7BBFA9FD030091","original":["\(Fixture.originalHex)","\(patchedHex)"]}
        """
        let restore = try Fixture.config(targets: [Fixture.target(entries: [restoreEntry])])
        try Patcher.patch(binary: binary, config: restore)
        #expect(try Data(contentsOf: binary) == before)
    }

    @Test func legacyConfigRemainsCompatible() throws {
        let config = try Fixture.config(targets: [Fixture.target(entries: [Fixture.entry(original: nil)])])
        #expect(config.targets[0].binary == "Contents/MacOS/WeChat")
        #expect(config.targets[0].entries[0].original == nil)
    }

    @Test func invalidConfigIsRejected() throws {
        for path in ["/tmp/WeChat", "../WeChat", "Contents/../WeChat", "Contents//WeChat", ""] {
            #expect(throws: DecodingError.self) { try Fixture.config(targets: [Fixture.target(binary: path)]) }
        }
        for asm in ["", "0", "GG"] {
            #expect(throws: DecodingError.self) { try Fixture.config(targets: [Fixture.target(entries: [Fixture.entry(asm: asm)])]) }
        }
        #expect(throws: DecodingError.self) { try Fixture.config(targets: [Fixture.target(entries: [Fixture.entry(original: "FD7B")])]) }
    }

    @Test func thinPatchChangesOnlyConfiguredBytes() throws {
        let directory = try Fixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let binary = directory.appendingPathComponent("WeChat")
        let before = Fixture.thin()
        try Fixture.write(before, to: binary)
        try Patcher.patch(binary: binary, config: Fixture.config())
        var expected = before
        expected.replaceSubrange(256..<264, with: Fixture.patch)
        #expect(try Data(contentsOf: binary) == expected)
    }

    @Test(arguments: [(false, false), (false, true), (true, false), (true, true)])
    func universalPatchLeavesIntelSliceUntouched(variant: (Bool, Bool)) throws {
        let directory = try Fixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let binary = directory.appendingPathComponent("WeChat")
        let before = Fixture.fat(fat64: variant.0, swapped: variant.1)
        try Fixture.write(before, to: binary)
        try Patcher.patch(binary: binary, config: Fixture.config())
        var expected = before
        expected.replaceSubrange(1280..<1288, with: Fixture.patch)
        #expect(try Data(contentsOf: binary) == expected)
    }

    @Test func allOriginalBytesAreCheckedBeforeAnyWrite() throws {
        let directory = try Fixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let binary = directory.appendingPathComponent("WeChat")
        let before = Fixture.thin()
        try Fixture.write(before, to: binary)
        let config = try Fixture.config(targets: [Fixture.target(entries: [Fixture.entry(), Fixture.entry(address: Fixture.address + 32)])])
        #expect(throws: Patcher.Error.self) { try Patcher.patch(binary: binary, config: config) }
        #expect(try Data(contentsOf: binary) == before)
    }

    @Test func alreadyPatchedBytesAreAcceptedButFingerprintTailMustMatch() throws {
        let directory = try Fixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let binary = directory.appendingPathComponent("WeChat")
        try Fixture.write(Fixture.thin(), to: binary)
        let config = try Fixture.config()
        try Patcher.patch(binary: binary, config: config)
        let patched = try Data(contentsOf: binary)
        try Patcher.patch(binary: binary, config: config)
        #expect(try Data(contentsOf: binary) == patched)
        var changed = patched
        changed[264] ^= 0xff
        try changed.write(to: binary)
        #expect(throws: Patcher.Error.self) { try Patcher.patch(binary: binary, config: config) }
        #expect(try Data(contentsOf: binary) == changed)
    }

    @Test func virtualOnlyAddressesAndTruncatedFingerprintsAreRejected() throws {
        let directory = try Fixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let binary = directory.appendingPathComponent("WeChat")
        let before = Fixture.thin()
        try Fixture.write(before, to: binary)
        for address: UInt64 in [0x100000500, 0x1000001fc] {
            let config = try Fixture.config(targets: [Fixture.target(entries: [Fixture.entry(address: address)])])
            #expect(throws: Patcher.Error.self) { try Patcher.patch(binary: binary, config: config) }
            #expect(try Data(contentsOf: binary) == before)
        }
    }

    @Test func malformedLoadCommandsAreRejectedWithoutWrites() throws {
        let directory = try Fixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let binary = directory.appendingPathComponent("WeChat")
        var before = Fixture.thin()
        Fixture.put(UInt32(0), in: &before, at: 36)
        try Fixture.write(before, to: binary)
        #expect(throws: Patcher.Error.self) { try Patcher.patch(binary: binary, config: Fixture.config()) }
        #expect(try Data(contentsOf: binary) == before)
    }

    @Test func changedBinaryIsRejectedAfterPreparation() throws {
        let directory = try Fixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let binary = directory.appendingPathComponent("WeChat")
        var changed = Fixture.thin()
        try Fixture.write(changed, to: binary)
        let plan = try Patcher.prepare(binary: binary, entries: Fixture.config().targets[0].entries)
        changed[256] ^= 0xff
        try changed.write(to: binary)
        #expect(throws: Patcher.Error.self) { try Patcher.apply(plan) }
        #expect(try Data(contentsOf: binary) == changed)
    }

    @Test func dylibTargetAndDryRunSupportAppPathsWithSpaces() async throws {
        let directory = try Fixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = directory.appendingPathComponent("WeChat Test.app", isDirectory: true)
        let binary = app.appendingPathComponent("Contents/Resources/wechat.dylib")
        let before = Fixture.thin()
        try Fixture.write(before, to: binary)
        let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleVersion": "270627"], format: .xml, options: 0)
        try Fixture.write(plist, to: app.appendingPathComponent("Contents/Info.plist"))
        #expect(try await Command.version(app: app) == "270627")
        let config = try Fixture.config(targets: [Fixture.target(binary: "Contents/Resources/wechat.dylib")])
        try await Command.patch(app: app, config: config, dryRun: true)
        #expect(try Data(contentsOf: binary) == before)
        try await Command.patch(app: app, config: config)
        #expect(try Data(contentsOf: binary).subdata(in: 256..<264) == Fixture.patch)
    }

    @Test func everyBinaryIsValidatedBeforeAnyBinaryIsPatched() async throws {
        let directory = try Fixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = directory.appendingPathComponent("WeChat.app", isDirectory: true)
        let main = app.appendingPathComponent("Contents/MacOS/WeChat")
        let dylib = app.appendingPathComponent("Contents/Resources/wechat.dylib")
        let before = Fixture.thin()
        try Fixture.write(before, to: main)
        var changed = before
        changed[256] ^= 0xff
        try Fixture.write(changed, to: dylib)
        let config = try Fixture.config(targets: [Fixture.target(), Fixture.target(binary: "Contents/Resources/wechat.dylib")])
        await #expect(throws: Patcher.Error.self) { try await Command.patch(app: app, config: config) }
        #expect(try Data(contentsOf: main) == before)
        #expect(try Data(contentsOf: dylib) == changed)
    }

    @Test func symlinkTargetsOutsideAppAreRejected() async throws {
        let directory = try Fixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = directory.appendingPathComponent("WeChat.app", isDirectory: true)
        let binary = app.appendingPathComponent("Contents/Resources/wechat.dylib")
        let outside = directory.appendingPathComponent("outside.dylib")
        let before = Fixture.thin()
        try Fixture.write(before, to: outside)
        try FileManager.default.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: binary, withDestinationURL: outside)
        let config = try Fixture.config(targets: [Fixture.target(binary: "Contents/Resources/wechat.dylib")])
        await #expect(throws: Command.Error.self) { try await Command.patch(app: app, config: config) }
        #expect(try Data(contentsOf: outside) == before)
    }
}
