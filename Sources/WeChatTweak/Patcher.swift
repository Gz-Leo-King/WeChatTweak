//
//  Patcher.swift
//  WeChatTweak
//
//  Created by Sunny Young on 2025/12/4.
//

import MachO
import Foundation

struct Patcher {
    enum Error: LocalizedError {
        case invalidFile
        case not64BitMachO(magic: UInt32)
        case vaNotFound(arch: String, va: UInt64)
        case noArchMatched
        case originalBytesMismatch(arch: String, va: UInt64)
        case overlappingPatches
        case binaryChanged

        var errorDescription: String? {
            switch self {
            case .invalidFile:
                return "Invalid or truncated Mach-O file"
            case let .not64BitMachO(magic):
                return "Not a 64-bit Mach-O file (magic: 0x\(String(magic, radix: 16)))"
            case let .vaNotFound(arch, va):
                return "[\(arch)] No file-backed executable bytes at VA 0x\(String(va, radix: 16))"
            case .noArchMatched:
                return "No configured architecture matches this binary"
            case let .originalBytesMismatch(arch, va):
                return "[\(arch)] Original bytes do not match at VA 0x\(String(va, radix: 16)); refusing to patch"
            case .overlappingPatches:
                return "Conflicting patches overlap"
            case .binaryChanged:
                return "Binary changed after validation; refusing to patch"
            }
        }
    }

    struct Plan {
        let binary: URL
        fileprivate let fileSize: UInt64
        fileprivate let patches: [Patch]
    }

    fileprivate struct Patch {
        let offset: UInt64
        let bytes: Data
        let before: Data
    }

    private struct Slice {
        let cpu: UInt32
        let offset: UInt64
        let size: UInt64
    }

    private struct Segment {
        let address: UInt64
        let size: UInt64
        let fileOffset: UInt64
        let fileSize: UInt64
        let executable: Bool
    }

    private struct Image {
        let data: Data
        var size: UInt64 { UInt64(data.count) }

        func bytes(at offset: UInt64, count: Int) throws -> Data {
            guard count >= 0, offset <= size, UInt64(count) <= size - offset else {
                throw Error.invalidFile
            }
            return data.subdata(in: Int(offset)..<(Int(offset) + count))
        }

        func integer<T: FixedWidthInteger>(at offset: UInt64, as: T.Type, bigEndian: Bool = false) throws -> T {
            guard offset <= size, UInt64(MemoryLayout<T>.size) <= size - offset else {
                throw Error.invalidFile
            }
            let value = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: Int(offset), as: T.self) }
            return bigEndian ? T(bigEndian: value) : T(littleEndian: value)
        }

        func slices() throws -> [Slice] {
            let magic = try integer(at: 0, as: UInt32.self, bigEndian: true)
            let fat64 = magic == FAT_MAGIC_64 || magic == FAT_CIGAM_64
            guard fat64 || magic == FAT_MAGIC || magic == FAT_CIGAM else {
                let thinMagic = try integer(at: 0, as: UInt32.self)
                guard thinMagic == MH_MAGIC_64 else { throw Error.not64BitMachO(magic: thinMagic) }
                guard size >= 32 else { throw Error.invalidFile }
                return [Slice(cpu: try integer(at: 4, as: UInt32.self), offset: 0, size: size)]
            }

            let bigEndian = magic == FAT_MAGIC || magic == FAT_MAGIC_64
            let count = try integer(at: 4, as: UInt32.self, bigEndian: bigEndian)
            let entrySize: UInt64 = fat64 ? 32 : 20
            guard UInt64(count) <= (size - 8) / entrySize else { throw Error.invalidFile }
            let tableEnd = 8 + UInt64(count) * entrySize
            var slices: [Slice] = []
            for index in 0..<count {
                let entry = 8 + UInt64(index) * entrySize
                let cpu = try integer(at: entry, as: UInt32.self, bigEndian: bigEndian)
                let offset: UInt64
                let length: UInt64
                if fat64 {
                    offset = try integer(at: entry + 8, as: UInt64.self, bigEndian: bigEndian)
                    length = try integer(at: entry + 16, as: UInt64.self, bigEndian: bigEndian)
                } else {
                    offset = UInt64(try integer(at: entry + 8, as: UInt32.self, bigEndian: bigEndian))
                    length = UInt64(try integer(at: entry + 12, as: UInt32.self, bigEndian: bigEndian))
                }
                guard offset >= tableEnd, offset <= size, length >= 32, length <= size - offset else {
                    throw Error.invalidFile
                }
                slices.append(Slice(cpu: cpu, offset: offset, size: length))
            }
            return slices
        }

        func segments(in slice: Slice) throws -> [Segment] {
            let magic = try integer(at: slice.offset, as: UInt32.self)
            guard magic == MH_MAGIC_64 else { throw Error.not64BitMachO(magic: magic) }
            guard try integer(at: slice.offset + 4, as: UInt32.self) == slice.cpu else {
                throw Error.invalidFile
            }
            let count = try integer(at: slice.offset + 16, as: UInt32.self)
            let commandBytes = try integer(at: slice.offset + 20, as: UInt32.self)
            guard UInt64(commandBytes) <= slice.size - 32, count <= commandBytes / 8 else {
                throw Error.invalidFile
            }
            var offset = slice.offset + 32
            let end = offset + UInt64(commandBytes)
            var segments: [Segment] = []
            for _ in 0..<count {
                guard offset <= end, end - offset >= 8 else { throw Error.invalidFile }
                let command = try integer(at: offset, as: UInt32.self)
                let length = try integer(at: offset + 4, as: UInt32.self)
                guard length >= 8, length % 8 == 0, UInt64(length) <= end - offset else {
                    throw Error.invalidFile
                }
                if command == LC_SEGMENT_64 {
                    guard length >= 72 else { throw Error.invalidFile }
                    let fileOffset = try integer(at: offset + 40, as: UInt64.self)
                    let fileSize = try integer(at: offset + 48, as: UInt64.self)
                    guard fileOffset <= slice.size, fileSize <= slice.size - fileOffset else {
                        throw Error.invalidFile
                    }
                    segments.append(Segment(
                        address: try integer(at: offset + 24, as: UInt64.self),
                        size: try integer(at: offset + 32, as: UInt64.self),
                        fileOffset: fileOffset,
                        fileSize: fileSize,
                        executable: try integer(at: offset + 60, as: UInt32.self) & 4 != 0
                    ))
                }
                offset += UInt64(length)
            }
            guard offset == end else { throw Error.invalidFile }
            return segments
        }
    }

    // Prepare every write and validate original bytes before opening the file for updating.
    static func prepare(binary: URL, entries: [Config.Entry]) throws -> Plan {
        guard !entries.isEmpty else { throw Error.noArchMatched }
        let image = Image(data: try Data(contentsOf: binary, options: .mappedIfSafe))
        var patches: [Patch] = []
        var matched = false
        for slice in try image.slices() {
            let matching = entries.filter { $0.arch.cpu == slice.cpu }
            guard !matching.isEmpty else { continue }
            matched = true
            let segments = try image.segments(in: slice)
            for entry in matching {
                let count = entry.original?.first?.count ?? entry.asm.count
                guard let segment = segments.first(where: {
                    guard $0.executable, entry.addr >= $0.address else { return false }
                    let delta = entry.addr - $0.address
                    return delta < $0.size && UInt64(count) <= $0.size - delta
                        && delta < $0.fileSize && UInt64(count) <= $0.fileSize - delta
                }) else {
                    throw Error.vaNotFound(arch: entry.arch.rawValue, va: entry.addr)
                }
                let offset = slice.offset + segment.fileOffset + (entry.addr - segment.address)
                let before = try image.bytes(at: offset, count: count)
                if let originals = entry.original {
                    guard originals.contains(where: {
                        before == $0 || before == entry.asm + $0.dropFirst(entry.asm.count)
                    }) else {
                        throw Error.originalBytesMismatch(arch: entry.arch.rawValue, va: entry.addr)
                    }
                }
                let location = "[\(entry.arch.rawValue)] VA=0x\(String(entry.addr, radix: 16)), fileoff=0x\(String(offset, radix: 16))"
                if before.prefix(entry.asm.count) == entry.asm {
                    print("\(location) already patched")
                    continue
                }
                if patches.contains(where: { $0.offset == offset && $0.bytes == entry.asm }) {
                    continue
                }
                guard !patches.contains(where: {
                    offset < $0.offset + UInt64($0.bytes.count) && $0.offset < offset + UInt64(entry.asm.count)
                }) else { throw Error.overlappingPatches }
                print("\(location) \(entry.original == nil ? "no original-byte fingerprint (legacy config)" : "original bytes verified")")
                patches.append(Patch(offset: offset, bytes: entry.asm, before: before))
            }
        }
        guard matched else { throw Error.noArchMatched }
        return Plan(binary: binary, fileSize: image.size, patches: patches)
    }

    static func apply(_ plan: Plan) throws {
        guard !plan.patches.isEmpty else { return }
        let file = try FileHandle(forUpdating: plan.binary)
        defer { try? file.close() }
        guard try file.seekToEnd() == plan.fileSize else { throw Error.binaryChanged }
        for patch in plan.patches {
            try file.seek(toOffset: patch.offset)
            guard try file.read(upToCount: patch.before.count) == patch.before else {
                throw Error.binaryChanged
            }
        }
        for patch in plan.patches {
            try file.seek(toOffset: patch.offset)
            try file.write(contentsOf: patch.bytes)
        }
        try file.synchronize()
    }

    static func patch(binary: URL, config: Config) throws {
        try apply(prepare(binary: binary, entries: config.targets.flatMap { $0.entries }))
    }
}
