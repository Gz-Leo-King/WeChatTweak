//
//  main.swift
//
//  Created by Sunny Young.
//

import Foundation
import Dispatch
import ArgumentParser

// MARK: Versions
extension Tweak {
    struct Versions: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List all supported WeChat versions")

        @OptionGroup
        var options: Tweak.Options

        mutating func run() async throws {
            print("------ Current version ------")
            print(try await Command.version(app: options.app) ?? "unknown")
            print("------ Supported versions ------")
            try await Config.load(url: options.config).forEach({ print($0.version) })
            Darwin.exit(EXIT_SUCCESS)
        }
    }
}

// MARK: Patch
extension Tweak {
    struct Patch: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Patch WeChat.app")

        @OptionGroup
        var options: Tweak.Options

        @Flag(help: "Validate target addresses and original bytes without modifying or re-signing WeChat")
        var dryRun = false

        @Flag(help: "Retain original messages and WeChat's native recall notice (supported builds only)")
        var revokeTip = false

        @Flag(help: "Explicitly allow ad-hoc signed libraries for this app only; SIP, sandbox, and executable-memory permissions are unchanged")
        var allowAdHocLibraries = false

        mutating func run() async throws {
            print("------ Version ------")
            let version = try await Command.version(app: options.app)
            print("WeChat version: \(version ?? "unknown")")

            print("------ Config ------")
            guard let available = (try await Config.load(url: options.config)).first(where: { $0.version == version }) else {
                throw Error.unsupportedVersion
            }
            if revokeTip && !available.targets.contains(where: { $0.identifier == "revoke-keeptip" }) {
                throw Error.unsupportedRevokeTip
            }
            let config = available.selecting(revokeTip: revokeTip)
            print("Matched build: \(config.version)")
            print("Recall mode: \(revokeTip ? "retain message + native recall notice" : "silent")")

            // Static signature verification did not catch this build's launch-time library
            // validation failure. Reject the default signature unless the app-scoped exception
            // is explicitly authorized. This flag is consent, not proof of a passed launch test;
            // a disposable copy must be launch-verified before modifying the installed app.
            guard dryRun || config.version != "270627" || allowAdHocLibraries else {
                throw Error.unverifiedSigning
            }

            print("------ Validate ------")
            let backup = try await Command.patch(
                app: options.app,
                config: config,
                dryRun: dryRun
            )
            if dryRun {
                print("Validation passed. Dry run: no files or signatures were changed.")
                Darwin.exit(EXIT_SUCCESS)
            }
            print("Done!")

            print("------ Resign ------")
            do {
                try await Command.resign(app: options.app, allowAdHocLibraries: allowAdHocLibraries)
            } catch {
                if let backup {
                    throw Command.Error.modificationFailed(reason: error.localizedDescription, backup: backup.app)
                }
                throw error
            }
            print("Done!")

            Darwin.exit(EXIT_SUCCESS)
        }
    }

}

// MARK: Tweak
struct Tweak: AsyncParsableCommand {
    enum Error: LocalizedError {
        case invalidApp
        case invalidConfig
        case invalidVersion
        case unsupportedVersion
        case unsupportedRevokeTip
        case unverifiedSigning

        var errorDescription: String? {
            switch self {
            case .invalidApp:
                return "Invalid app path"
            case .invalidConfig:
                return "Invalid patch config"
            case .invalidVersion:
                return "Invalid app version"
            case .unsupportedVersion:
                return "Unsupported WeChat version"
            case .unsupportedRevokeTip:
                return "Native recall notices are not configured for this build; no files were changed"
            case .unverifiedSigning:
                return "Build 270627 cannot launch with the default ad-hoc signature. Installation requires explicitly authorizing the app-scoped library-validation exception with --allow-ad-hoc-libraries. --dry-run remains read-only. No files were changed."
            }
        }
    }

    struct Options: ParsableArguments {
        @Option(
            name: .shortAndLong,
            help: "Path of WeChat.app",
            transform: {
                guard FileManager.default.fileExists(atPath: $0) else {
                    throw Error.invalidApp
                }
                return URL(fileURLWithPath: $0)
            }
        )
        var app: URL = URL(fileURLWithPath: "/Applications/WeChat.app", isDirectory: true)

        @Option(
            name: .shortAndLong,
            help: "Local path or Remote URL of config.json",
            transform: {
                if FileManager.default.fileExists(atPath: $0) {
                    return URL(fileURLWithPath: $0)
                } else {
                    guard let url = URL(string: $0) else {
                        throw Error.invalidConfig
                    }
                    return url
                }
            }
        )
        var config: URL = URL(string:"https://raw.githubusercontent.com/sunnyyoung/WeChatTweak/refs/heads/master/config.json")!
    }

    static let configuration = CommandConfiguration(
        commandName: "wechattweak",
        abstract: "A command-line tool for tweaking WeChat.",
        subcommands: [
            Versions.self,
            Patch.self
        ]
    )

    mutating func run() async throws {
        print(Tweak.helpMessage())
        Darwin.exit(EXIT_SUCCESS)
    }
}

Task {
    await Tweak.main()
}

Dispatch.dispatchMain()
