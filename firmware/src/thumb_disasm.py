#!/usr/bin/env python3
"""Offline ARMv6-M Thumb-16 disassembler used by the build audits."""

from __future__ import annotations
import pathlib
import re
import struct
import sys

BASE = 0x10000000
BIN_PATH = pathlib.Path(__file__).resolve().parent.parent / "stock" / "K31_DEUK_02_backup.bin"
DATA = BIN_PATH.read_bytes() if BIN_PATH.exists() else b""

CONDS = ["eq", "ne", "cs", "cc", "mi", "pl", "vs", "vc", "hi", "ls", "ge", "lt", "gt", "le", "al", "nv"]
REGS = [f"r{i}" for i in range(13)] + ["sp", "lr", "pc"]


def cstr_at(vaddr: int, maxlen: int = 80) -> str | None:
    off = vaddr - BASE
    if not (0 <= off < len(DATA)):
        return None
    end = DATA.find(b"\x00", off, min(len(DATA), off + maxlen))
    if end <= off:
        return None
    raw = DATA[off:end]
    if all(32 <= b < 127 or b in (9, 10, 13) for b in raw):
        return raw.decode("ascii").replace("\r", "\\r").replace("\n", "\\n")
    return None


def decode_bl(hw1: int, hw2: int, va: int) -> int:
    s = (hw1 >> 10) & 1
    imm10 = hw1 & 0x3FF
    j1 = (hw2 >> 13) & 1
    j2 = (hw2 >> 11) & 1
    imm11 = hw2 & 0x7FF
    i1 = ~(j1 ^ s) & 1
    i2 = ~(j2 ^ s) & 1
    imm25 = (s << 24) | (i1 << 23) | (i2 << 22) | (imm10 << 12) | (imm11 << 1)
    if s:
        imm25 -= 1 << 25
    return (va + 4 + imm25) & 0xFFFFFFFF


def reglist(mask: int) -> str:
    return ",".join(REGS[i] for i in range(16) if (mask >> i) & 1)


def disasm(start_va: int, end_va: int) -> list[str]:
    out = []
    off = start_va - BASE
    end_off = min(len(DATA) - 1, end_va - BASE)
    while off < end_off:
        va = BASE + off
        hw = struct.unpack_from("<H", DATA, off)[0]
        # 32-bit BL
        if (hw & 0xF800) == 0xF000 and off + 3 < len(DATA):
            hw2 = struct.unpack_from("<H", DATA, off + 2)[0]
            if (hw2 & 0xD000) == 0xD000:
                tgt = decode_bl(hw, hw2, va)
                out.append(f"0x{va:08X}: {hw:04X} {hw2:04X}  bl     0x{tgt:08X}")
                off += 4
                continue
        txt = f".hword 0x{hw:04X}"
        if hw == 0xBF00:
            txt = "nop"
        elif (hw & 0xFF00) == 0xB500:
            txt = f"push   {{{reglist((hw & 0xFF) | (0x4000 if hw & 0x100 else 0))}}}"
        elif (hw & 0xFE00) == 0xB400:
            txt = f"push   {{{reglist((hw & 0xFF) | (0x4000 if hw & 0x100 else 0))}}}"
        elif (hw & 0xFE00) == 0xBC00:
            txt = f"pop    {{{reglist((hw & 0xFF) | (0x8000 if hw & 0x100 else 0))}}}"
        elif hw == 0x4770:
            txt = "bx     lr"
        elif (hw & 0xFF87) == 0x4700:
            txt = f"bx     {REGS[(hw >> 3) & 0xF]}"
        elif (hw & 0xFF87) == 0x4780:
            txt = f"blx    {REGS[(hw >> 3) & 0xF]}"
        elif (hw & 0xF800) == 0x4800:
            rt = (hw >> 8) & 7
            pva = ((va + 4) & ~3) + ((hw & 0xFF) << 2)
            poff = pva - BASE
            if 0 <= poff <= len(DATA) - 4:
                val = struct.unpack_from("<I", DATA, poff)[0]
                s = cstr_at(val)
                note = f'  ; "{s}"' if s else ""
                txt = f"ldr    r{rt}, [pc, #0x{(hw & 0xFF)*4:X}]  ; =0x{val:08X}{note}"
        elif (hw & 0xF800) == 0xA000:
            rd = (hw >> 8) & 7
            tva = ((va + 4) & ~3) + ((hw & 0xFF) << 2)
            s = cstr_at(tva)
            note = f'  ; "{s}"' if s else ""
            txt = f"adr    r{rd}, 0x{tva:08X}{note}"
        elif (hw & 0xF800) == 0xE000:
            imm = hw & 0x7FF
            if imm & 0x400:
                imm -= 0x800
            tgt = (va + 4 + (imm << 1)) & 0xFFFFFFFF
            txt = f"b      0x{tgt:08X}"
        elif (hw & 0xF000) == 0xD000 and ((hw >> 8) & 0xF) < 14:
            cond = CONDS[(hw >> 8) & 0xF]
            imm = hw & 0xFF
            if imm & 0x80:
                imm -= 0x100
            tgt = (va + 4 + (imm << 1)) & 0xFFFFFFFF
            txt = f"b{cond:<5s} 0x{tgt:08X}"
        elif (hw & 0xF800) == 0x2000:
            txt = f"movs   r{(hw>>8)&7}, #0x{hw&0xFF:02X}"
        elif (hw & 0xF800) == 0x2800:
            txt = f"cmp    r{(hw>>8)&7}, #0x{hw&0xFF:02X}"
        elif (hw & 0xFF00) == 0x4600:
            rd = (hw & 7) | ((hw >> 4) & 8)
            rm = (hw >> 3) & 0xF
            txt = f"mov    {REGS[rd]}, {REGS[rm]}"
        elif (hw & 0xF800) == 0x3000:
            txt = f"adds   r{(hw>>8)&7}, #0x{hw&0xFF:02X}"
        elif (hw & 0xF800) == 0x3800:
            txt = f"subs   r{(hw>>8)&7}, #0x{hw&0xFF:02X}"
        elif (hw & 0xF800) == 0x6000:
            txt = f"str    r{hw&7}, [r{(hw>>3)&7}, #0x{((hw>>6)&0x1F)*4:X}]"
        elif (hw & 0xF800) == 0x6800:
            txt = f"ldr    r{hw&7}, [r{(hw>>3)&7}, #0x{((hw>>6)&0x1F)*4:X}]"
        elif (hw & 0xF800) == 0x7000:
            txt = f"strb   r{hw&7}, [r{(hw>>3)&7}, #0x{(hw>>6)&0x1F:X}]"
        elif (hw & 0xF800) == 0x7800:
            txt = f"ldrb   r{hw&7}, [r{(hw>>3)&7}, #0x{(hw>>6)&0x1F:X}]"
        elif (hw & 0xFF80) == 0xB000:
            txt = f"add    sp, #0x{(hw&0x7F)*4:X}"
        elif (hw & 0xFF80) == 0xB080:
            txt = f"sub    sp, #0x{(hw&0x7F)*4:X}"
        out.append(f"0x{va:08X}: {hw:04X}       {txt}")
        off += 2
    return out


def find_adr_refs(str_va: int) -> list[int]:
    """Find ADR instructions pointing near str_va (within -3..+3 bytes for word alignment)."""
    refs = []
    for off in range(0, len(DATA) - 2, 2):
        hw = struct.unpack_from("<H", DATA, off)[0]
        if (hw & 0xF800) == 0xA000:
            va = BASE + off
            tva = ((va + 4) & ~3) + ((hw & 0xFF) << 2)
            if abs(tva - str_va) <= 3:
                refs.append(va)
    return refs


def find_bl_callers(target_va: int) -> list[int]:
    callers = []
    for off in range(0, len(DATA) - 4, 2):
        hw = struct.unpack_from("<H", DATA, off)[0]
        if (hw & 0xF800) == 0xF000:
            hw2 = struct.unpack_from("<H", DATA, off + 2)[0]
            if (hw2 & 0xD000) == 0xD000:
                if decode_bl(hw, hw2, BASE + off) == target_va:
                    callers.append(BASE + off)
    return callers


def find_func_start(va: int, max_back: int = 0x200) -> int:
    off = va - BASE
    for back in range(0, max_back, 2):
        o = off - back
        if o < 0:
            break
        hw = struct.unpack_from("<H", DATA, o)[0]
        if (hw & 0xFF00) == 0xB500:
            return BASE + o
    return va - 0x20


def dump_section(title: str, start_va: int, end_va: int) -> None:
    print(f"\n{'='*78}\n{title} (0x{start_va:08X}..0x{end_va:08X})\n{'='*78}")
    for line in disasm(start_va, end_va):
        print(line)


def main() -> None:
    mode = sys.argv[1] if len(sys.argv) > 1 else "overview"
    if mode == "overview":
        print(f"Loaded: {BIN_PATH.name} ({len(DATA)} bytes)")
        dump_section("SystemInit / clock (0x100054CC)", 0x100054CC, 0x10005520)
        dump_section("__main (0x100000C0)", 0x100000C0, 0x10000100)
        # Find references to key strings
        keys = [
            "ble_adv_start",
            "ble_adv_stop",
            "do stop adv",
            "General Pair ADV",
            "Reconnect ADV",
            "HID - BLE_ADV_END",
            ">>>system_power_down",
            "GPADC_ADC_POWER_DOWN",
            "SYS_POWER_DOWN-----1",
            "SYS_POWER_DOWN-----2",
            "SYS_POWER_DOWN-----3",
            "Enter Sleep Mode",
            "flash crc: 0x%08X regcrc: 0x%08X tpfwlen: %d",
            "PORT2 Start Program...",
            "erase flash ",
            "Default-Flash is booting...",
            "@I2C-%02x",
            "cmd_fw_ota_init_new",
            "OTA_SPEC_CHECK_OK",
            "keycol (%d) row (%d)",
        ]
        print("\n=== String ADR cross-references ===")
        for k in keys:
            idx = DATA.find(k.encode("ascii"))
            if idx < 0:
                print(f"  {k!r}: NOT FOUND")
                continue
            sva = BASE + idx
            refs = find_adr_refs(sva)
            fstarts = [hex(find_func_start(r)) for r in refs]
            print(f"  0x{sva:08X} {k!r:46s} -> ADR={[hex(r) for r in refs]} func~{fstarts}")
    elif mode == "dis":
        s = int(sys.argv[2], 16)
        e = int(sys.argv[3], 16)
        dump_section(f"Disasm 0x{s:08X}..0x{e:08X}", s, e)
    elif mode == "callers":
        t = int(sys.argv[2], 16)
        cs = find_bl_callers(t)
        print(f"Callers of 0x{t:08X}: {[hex(c) for c in cs]}")
        for c in cs:
            print(f"  in func ~0x{find_func_start(c):08X}")
    elif mode == "ptr":
        t = int(sys.argv[2], 16)
        pat = struct.pack("<I", t)
        hits = [hex(BASE + i) for i in range(0, len(DATA) - 4, 4) if DATA[i : i + 4] == pat]
        print(f"32-bit ptrs to 0x{t:08X}: {hits}")


if __name__ == "__main__":
    main()
