//
//  Config.swift
//  WeChatTweak
//
//  Created by Sunny Young on 2025/12/5.
//

import Foundation
import MachO

struct Config: Decodable {
    enum Arch: String, Decodable {
        case arm64
        case x86_64

        var cpu: UInt32 {
            switch self {
            case .arm64:
                return UInt32(CPU_TYPE_ARM64)
            case .x86_64:
                return UInt32(CPU_TYPE_X86_64)
            }
        }
    }

    struct Entry: Decodable {
        let arch: Arch
        let addr: UInt64
        let asm: Data
        let original: [Data]?

        private enum CodingKeys: CodingKey {
            case arch
            case addr
            case asm
            case original
        }

        init(from decoder: any Decoder) throws {
            let container: KeyedDecodingContainer<CodingKeys> = try decoder.container(keyedBy: CodingKeys.self)
            self.arch = try container.decode(Arch.self, forKey: .arch)
            self.addr = try {
                let hex = try container.decode(String.self, forKey: .addr)
                guard let value = UInt64(hex, radix: 16) else {
                    throw DecodingError.dataCorruptedError(
                        forKey: CodingKeys.addr,
                        in: container,
                        debugDescription: "Invalid Entry.addr"
                    )
                }
                return value
            }()
            self.asm = try {
                let hex = try container.decode(String.self, forKey: .asm)
                guard let value = Data(hex: hex), !value.isEmpty else {
                    throw DecodingError.dataCorruptedError(
                        forKey: CodingKeys.asm,
                        in: container,
                        debugDescription: "Invalid Entry.asm"
                    )
                }
                return value
            }()
            let patchLength = asm.count
            self.original = try {
                guard container.contains(.original), try !container.decodeNil(forKey: .original) else {
                    return nil
                }
                let hexes: [String]
                if let hex = try? container.decode(String.self, forKey: .original) {
                    hexes = [hex]
                } else {
                    hexes = try container.decode([String].self, forKey: .original)
                }
                let values = hexes.compactMap { Data(hex: $0) }
                guard !values.isEmpty, values.count == hexes.count,
                      values.allSatisfy({ $0.count >= patchLength && $0.count == values[0].count }) else {
                    throw DecodingError.dataCorruptedError(
                        forKey: CodingKeys.original,
                        in: container,
                        debugDescription: "Entry.original must contain equal-length fingerprints covering Entry.asm"
                    )
                }
                return values
            }()
        }
    }

    struct Target: Decodable {
        let identifier: String
        let binary: String
        let entries: [Entry]

        private enum CodingKeys: CodingKey {
            case identifier
            case binary
            case entries
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.identifier = try container.decode(String.self, forKey: .identifier)
            self.binary = try container.decodeIfPresent(String.self, forKey: .binary) ?? "Contents/MacOS/WeChat"
            let components = binary.split(separator: "/", omittingEmptySubsequences: false)
            guard !components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
                throw DecodingError.dataCorruptedError(
                    forKey: CodingKeys.binary,
                    in: container,
                    debugDescription: "Target.binary must be a relative path inside WeChat.app"
                )
            }
            self.entries = try container.decode([Entry].self, forKey: .entries)
        }
    }

    let version: String
    let targets: [Target]

    func selecting(revokeTip: Bool) -> Config {
        Config(version: version, targets: targets.filter {
            $0.identifier != (revokeTip ? "revoke" : "revoke-keeptip")
        })
    }

    static func load(url: URL) async throws -> [Config] {
        if url.isFileURL {
            return try JSONDecoder().decode(
                [Config].self,
                from: Data(contentsOf: url)
            )
        } else {
            return try JSONDecoder().decode(
                [Config].self,
                from: try await URLSession.shared.data(from: url).0
            )
        }
    }
}

private extension Data {
    init?(hex: String) {
        let chars = Array(hex.utf8)
        guard chars.count % 2 == 0 else { return nil }

        self.init()
        self.reserveCapacity(chars.count / 2)

        func nibble(_ c: UInt8) -> UInt8? {
            switch c {
            case 48...57:  return c - 48       // '0'...'9'
            case 65...70:  return c - 55       // 'A'...'F'
            case 97...102: return c - 87       // 'a'...'f'
            default:       return nil
            }
        }

        var i = 0
        while i < chars.count {
            guard let hi = nibble(chars[i]),
                  let lo = nibble(chars[i + 1]) else { return nil }
            append(hi << 4 | lo)
            i += 2
        }
    }
}
