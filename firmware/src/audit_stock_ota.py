#!/usr/bin/env python3
"""Verify that native OTA routing, transfer, reply, reset, and hook frame restoration match stock."""
from hashlib import sha256
from pathlib import Path
from struct import unpack_from

HERE = Path(__file__).resolve().parent
STOCK_PATH = HERE.parent / "stock" / "K31_DEUK_02_backup.bin"
RELEASES_DIR = HERE.parent / "releases"
STOCK = STOCK_PATH.read_bytes()
BASE = 0x10000000
STOCK_OTA = (
    (0x4260, 0x4292),  # FF01 read
    (0x447C, 0x453C),  # FF01/FF02 write
    (0x4EA4, 0x4ED2),  # Reply staging
    (0x6B8C, 0x6DF6),  # Native command handlers
    (0x9C50, 0x9D76),  # Dispatcher before the extension
    (0x9D7A, 0xA3BA),  # Dispatcher exit, OTA queue and native reset
    (0xA9B4, 0xA9C4),  # Flash verification/commit ROM thunk
)
HANDLERS = {
    0x10: 0x6C60, 0x18: 0xA174, 0x22: 0xA174, 0x23: 0x6BD0,
    0x25: 0xA174, 0x27: 0x6C80, 0x28: 0xA04C, 0x29: 0x9D5A,
    0x2A: 0x6BB0, 0x2B: 0x02B0,
}


def halfword(image, offset):
    return unpack_from("<H", image, offset)[0]


def bl_target(image, offset):
    first, second = unpack_from("<HH", image, offset)
    assert first & 0xF800 == 0xF000 and second & 0xD000 == 0xD000
    sign = (first >> 10) & 1
    i1 = 1 ^ ((second >> 13) & 1) ^ sign
    i2 = 1 ^ ((second >> 11) & 1) ^ sign
    delta = (i1 << 23) | (i2 << 22) | ((first & 0x3FF) << 12) | ((second & 0x7FF) << 1)
    return offset + 4 + delta - (sign << 24)


def native_dispatch_target(image, opcode):
    """Walk the unlocked command selector to the first native call."""
    offset = 0x9CDA
    difference = 0
    for _ in range(24):
        insn = halfword(image, offset)
        if insn & 0xF800 == 0xF000:
            return bl_target(image, offset)
        if insn == 0x4788:  # BLX to the stock indirect callback in the 0x29 arm
            return offset
        if insn & 0xFF00 == 0x2800:  # CMP r0, #immediate
            difference = opcode - (insn & 0xFF)
        elif insn & 0xF000 == 0xD000:
            condition = (insn >> 8) & 0xF
            take = {0: difference == 0, 1: difference != 0, 12: difference > 0}[condition]
            if take:
                displacement = insn & 0xFF
                offset += 4 + 2 * (displacement - (256 if displacement & 128 else 0))
                continue
        elif insn & 0xF800 == 0xE000:
            displacement = insn & 0x7FF
            offset += 4 + 2 * (displacement - (2048 if displacement & 1024 else 0))
            continue
        else:
            # The selector loads only the opcode into r0 before its comparisons.
            # The remaining instructions at the selected destinations set up arguments.
            assert insn in {
                0x7820, 0x1C60, 0x4629, 0x4638, 0x2001, 0x4912, 0x7008,
                0x7860, 0x6809, 0x2204, 0x1C61, 0xA801,
            } or insn & 0xF800 == 0x4800, (hex(offset), hex(insn))
        offset += 2
    raise AssertionError(f"no native handler for stock opcode {opcode:#04x}")


def main():
    assert sha256(STOCK).hexdigest() == "7fac8bdbe9ba343a4386cacfe14c75c245499635ae6d7acab1a297258ae6f911"
    assert {op: native_dispatch_target(STOCK, op) for op in HANDLERS} == HANDLERS
    for name in ("K31_MOD_11.bin",):
        image = (RELEASES_DIR / name).read_bytes()
        for first, end in STOCK_OTA:
            assert image[first:end] == STOCK[first:end], (name, hex(first), hex(end))
        assert {op: native_dispatch_target(image, op) for op in HANDLERS} == HANDLERS
        stub = bl_target(image, 0x9D76)
        assert unpack_from("<HHH", image, stub) == (0xB51F, 0x4620, 0x4629)
        assert bl_target(image, stub + 6) >= 0x11200
        assert halfword(image, stub + 10) == 0xBD1F
        assert halfword(image, 0x9D7A) == 0xE7A1
        print(f"{name}: all 10 native routes match stock; transfer, reply and reset code match; hook restores its frame.")


if __name__ == "__main__":
    main()
