#!/usr/bin/env python3
"""Verify the compiled ARM64 marker against config.json without running WeChat.

Usage: python3 -I tools/verify_revoke_tip.py .build/revoke-tip-270627.o config.json
"""
import json
import struct
import sys
from pathlib import Path


def text_section(path):
    data = Path(path).read_bytes()
    magic, cpu, _, kind, commands, _, _, _ = struct.unpack_from("<IiiIIIII", data)
    assert magic == 0xFEEDFACF and cpu == 0x100000C and kind == 1, "Expected an ARM64 Mach-O object"
    offset = 32
    for _ in range(commands):
        command, length = struct.unpack_from("<II", data, offset)
        assert length >= 8 and offset + length <= len(data)
        if command == 0x19:
            sections = struct.unpack_from("<I", data, offset + 64)[0]
            for index in range(sections):
                section = offset + 72 + 80 * index
                if data[section:section + 16].rstrip(b"\0") == b"__text":
                    _, size, file_offset = struct.unpack_from("<QQI", data, section + 32)
                    result = data[file_offset:file_offset + size]
                    assert len(result) == size
                    return result
        offset += length
    raise AssertionError("No __text section")


def branch_target(address, instruction):
    assert instruction & 0xFC000000 == 0x14000000, "Expected B instruction"
    immediate = instruction & 0x3FFFFFF
    if immediate & 0x2000000:
        immediate -= 0x4000000
    return address + immediate * 4


def main():
    payload = text_section(sys.argv[1])
    config = next(x for x in json.loads(Path(sys.argv[2]).read_text()) if x["version"] == "270627")
    target = next(x for x in config["targets"] if x["identifier"] == "revoke-keeptip")
    assert target["binary"] == "Contents/Resources/wechat.dylib"
    entries = {int(x["addr"], 16): x for x in target["entries"]}
    assert len(payload) == 348
    assert bytes.fromhex(entries[0x528FB58]["asm"]) == payload, "Config differs from compiled assembly"
    assert bytes.fromhex(entries[0x528FB58]["original"]) == bytes(len(payload))
    hook = struct.unpack("<I", bytes.fromhex(entries[0x41326C8]["asm"]))[0]
    assert branch_target(0x41326C8, hook) == 0x528FB58
    replay = bytes.fromhex("93020052")
    offsets = [i for i in range(0, len(payload), 4) if payload[i:i + 4] == replay]
    assert len(offsets) == 1, "Original eor must be replayed once"
    offset = offsets[0] + 4
    instruction = struct.unpack_from("<I", payload, offset)[0]
    assert branch_target(0x528FB58 + offset, instruction) == 0x41326CC
    assert payload[offset + 4:] == bytes(len(payload) - offset - 4)
    print("Verified 348-byte payload, original instruction replay, both branches, and zero padding.")


if __name__ == "__main__":
    main()
