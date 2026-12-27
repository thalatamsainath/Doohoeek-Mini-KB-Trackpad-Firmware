#!/usr/bin/env python3
"""Build K31_MOD_11.bin (or minimal K31_STAGE1_11.bin with --stage1) from
K31_DEUK_02_backup.bin + compiled k31_mod.c.

Compiles k31_mod.c with Apple clang (thumbv6m-none-eabi / Cortex-M0), links
all .text/.rodata sections directly at 0x10011200 using a strict ELF32 loader,
applies verified Thumb-1 hooks with original-byte assertions, and re-disassembles
every patched site. Does NOT touch any hardware.
"""

from __future__ import annotations

import hashlib
import pathlib
import struct
import subprocess
import sys

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import thumb_disasm as dis  # noqa: E402

BASE = 0x10000000
PAYLOAD_VA = 0x10011200
PAYLOAD_OFF = PAYLOAD_VA - BASE

STOCK_BIN = HERE.parent / "stock" / "K31_DEUK_02_backup.bin"
EXPECTED_STOCK_SIZE = 69_972
EXPECTED_STOCK_SUM16 = 0xD0F3
EXPECTED_STOCK_SHA256 = "7fac8bdbe9ba343a4386cacfe14c75c245499635ae6d7acab1a297258ae6f911"

MOD_C = HERE / "k31_mod.c"
MOD_O = HERE / "k31_mod.o"
OUT_BIN_MOD = HERE.parent / "releases" / "K31_MOD_11.bin"
OUT_BIN_STAGE1 = HERE.parent / "releases" / "K31_STAGE1_11.bin"

SHT_SYMTAB = 2
SHT_STRTAB = 3
SHT_RELA = 4
SHT_NOBITS = 8
SHT_REL = 9
SHF_ALLOC = 0x2

R_ARM_ABS32 = 2
R_ARM_REL32 = 3
R_ARM_THM_CALL = 10
R_ARM_THM_PC8 = 20
R_ARM_THM_JUMP24 = 30
R_ARM_PREL31 = 42
R_ARM_THM_JUMP11 = 102
R_ARM_THM_JUMP8 = 103


def encode_thumb_bl(src_va: int, dst_va: int) -> bytes:
    """Encode a 32-bit Thumb BL instruction (works on Cortex-M0)."""
    dst = dst_va & ~1
    offset = dst - (src_va + 4)
    if not (-(1 << 24) <= offset < (1 << 24)):
        raise ValueError(f"BL out of range: 0x{src_va:08X} -> 0x{dst:08X} ({offset})")
    assert (offset & 1) == 0
    s = (offset >> 24) & 1
    i1 = (offset >> 23) & 1
    i2 = (offset >> 22) & 1
    j1 = (~i1 ^ s) & 1
    j2 = (~i2 ^ s) & 1
    imm10 = (offset >> 12) & 0x3FF
    imm11 = (offset >> 1) & 0x7FF
    hw1 = 0xF000 | (s << 10) | imm10
    hw2 = 0xD000 | (j1 << 13) | (j2 << 11) | imm11
    return struct.pack("<HH", hw1, hw2)


def decode_thumb_bl(src_va: int, hw1: int, hw2: int) -> int | None:
    """Decode a 32-bit Thumb BL instruction, or return None if not BL."""
    if (hw1 & 0xF800) != 0xF000 or (hw2 & 0xD000) != 0xD000:
        return None
    s = (hw1 >> 10) & 1
    imm10 = hw1 & 0x3FF
    j1 = (hw2 >> 13) & 1
    j2 = (hw2 >> 11) & 1
    imm11 = hw2 & 0x7FF
    i1 = (~j1 ^ s) & 1
    i2 = (~j2 ^ s) & 1
    offset = (s << 24) | (i1 << 23) | (i2 << 22) | (imm10 << 12) | (imm11 << 1)
    if s:
        offset -= 1 << 25
    return src_va + 4 + offset


def encode_thumb_b16(src_va: int, dst_va: int) -> bytes:
    """Encode a 16-bit unconditional Thumb B instruction."""
    offset = (dst_va & ~1) - (src_va + 4)
    if not (-2048 <= offset <= 2046) or (offset & 1) != 0:
        raise ValueError(f"B16 out of range: 0x{src_va:08X} -> 0x{dst_va:08X} ({offset})")
    return struct.pack("<H", 0xE000 | ((offset >> 1) & 0x7FF))


def compile_mod(stage1: bool) -> None:
    cmd = [
        "clang",
        "--target=thumbv6m-none-eabi",
        "-mcpu=cortex-m0",
        "-Os",
        "-ffreestanding",
        "-nostdlib",
        "-fno-builtin",
        "-fno-jump-tables",
        "-fno-stack-protector",
        "-fno-unwind-tables",
        "-fno-asynchronous-unwind-tables",
        f"-DK31_STAGE1_ONLY={1 if stage1 else 0}",
        "-Wall",
        "-Wextra",
        "-Werror",
        "-c",
        str(MOD_C),
        "-o",
        str(MOD_O),
    ]
    print("Compiling:", " ".join(cmd))
    subprocess.run(cmd, check=True)


def link_elf(
    obj_path: pathlib.Path, base_va: int
) -> tuple[bytes, dict[str, int], dict[int, str], list[tuple[int, int]]]:
    d = obj_path.read_bytes()
    assert d[:4] == b"\x7fELF" and d[4] == 1 and d[5] == 1, "Expected ELF32 little-endian"
    e_shoff, = struct.unpack_from("<I", d, 32)
    e_shentsize, e_shnum, e_shstrndx = struct.unpack_from("<HHH", d, 46)

    sections = []
    for i in range(e_shnum):
        off = e_shoff + i * e_shentsize
        name_off, sh_type, sh_flags, sh_addr, sh_offset, sh_size, sh_link, sh_info, sh_addralign, sh_entsize = (
            struct.unpack_from("<10I", d, off)
        )
        sections.append(
            {
                "idx": i,
                "name_off": name_off,
                "type": sh_type,
                "flags": sh_flags,
                "offset": sh_offset,
                "size": sh_size,
                "link": sh_link,
                "info": sh_info,
                "align": max(1, sh_addralign),
                "entsize": sh_entsize,
            }
        )

    shstr_off = sections[e_shstrndx]["offset"]
    for s in sections:
        end = d.index(0, shstr_off + s["name_off"])
        s["name"] = d[shstr_off + s["name_off"] : end].decode("ascii")

    # Verify zero writable .data/.bss
    for s in sections:
        if (s["flags"] & SHF_ALLOC) and s["size"] > 0:
            if s["type"] == SHT_NOBITS or s["name"].startswith(".bss"):
                raise AssertionError(f"Unexpected .bss section {s['name']} ({s['size']} B)")
            if s["name"].startswith(".data"):
                raise AssertionError(f"Unexpected writable .data section {s['name']} ({s['size']} B)")

    # Lay out allocatable code first, then rodata (skip ARM unwind metadata)
    alloc_secs = [
        s for s in sections
        if (s["flags"] & SHF_ALLOC)
        and s["size"] > 0
        and not s["name"].startswith((".ARM.exidx", ".ARM.extab"))
    ]
    alloc_secs.sort(key=lambda s: (0 if s["name"].startswith(".text") else 1, s["idx"]))

    out = bytearray()
    sec_va: dict[int, int] = {}
    for s in alloc_secs:
        align = s["align"]
        pad = (-len(out)) % align
        out.extend(b"\x00" * pad)
        sec_va[s["idx"]] = base_va + len(out)
        out.extend(d[s["offset"] : s["offset"] + s["size"]])
        print(f"  link {s['name']:24s} -> 0x{sec_va[s['idx']]:08X} ({s['size']:4d} B, align {align})")

    # Pad total payload to 4 bytes
    while len(out) % 4 != 0:
        out.append(0x00)

    # Parse symbol table
    symtab_sec = next(s for s in sections if s["type"] == SHT_SYMTAB)
    strtab_off = sections[symtab_sec["link"]]["offset"]
    syms = []
    count = symtab_sec["size"] // symtab_sec["entsize"]
    sym_addr: dict[str, int] = {}
    func_syms: dict[int, str] = {}
    mapping_syms: dict[int, list[tuple[int, str]]] = {}
    for i in range(count):
        so = symtab_sec["offset"] + i * symtab_sec["entsize"]
        st_name, st_value, st_size, st_info, st_other, st_shndx = struct.unpack_from("<IIIBBH", d, so)
        end = d.index(0, strtab_off + st_name)
        name = d[strtab_off + st_name : end].decode("ascii")
        st_type = st_info & 0xF
        if st_shndx == 0:
            val = st_value
            defined = False
        elif st_shndx == 0xFFF1:  # SHN_ABS
            val = st_value
            defined = True
        elif st_shndx in sec_va:
            val = sec_va[st_shndx] + st_value
            defined = True
        else:
            val = 0
            defined = False
        syms.append(
            {
                "name": name,
                "value": val,
                "raw_value": st_value,
                "type": st_type,
                "shndx": st_shndx,
                "defined": defined,
            }
        )
        if defined and name:
            if name.startswith(("$t", "$d")) and st_shndx in sec_va:
                mapping_syms.setdefault(st_shndx, []).append((val, name[:2]))
            elif not name.startswith("$"):
                sym_addr[name] = val
                if st_type == 2:  # STT_FUNC
                    func_syms[val & ~1] = name

    # Apply relocations
    for s in sections:
        if s["type"] == SHT_REL and s["info"] in sec_va:
            tgt_sec_va = sec_va[s["info"]]
            rcount = s["size"] // s["entsize"]
            for i in range(rcount):
                ro = s["offset"] + i * s["entsize"]
                r_offset, r_info = struct.unpack_from("<II", d, ro)
                r_sym = r_info >> 8
                r_type = r_info & 0xFF
                sym = syms[r_sym]
                if not sym["defined"]:
                    raise AssertionError(f"Undefined symbol in {s['name']}: {sym['name']!r}")
                p_va = tgt_sec_va + r_offset
                p_off = p_va - base_va
                s_val = sym["value"]

                if r_type == R_ARM_ABS32:
                    addend, = struct.unpack_from("<I", out, p_off)
                    struct.pack_into("<I", out, p_off, (s_val + addend) & 0xFFFFFFFF)
                elif r_type == R_ARM_REL32:
                    addend, = struct.unpack_from("<i", out, p_off)
                    struct.pack_into("<i", out, p_off, s_val + addend - p_va)
                elif r_type in (R_ARM_THM_CALL, R_ARM_THM_JUMP24):
                    hw1, hw2 = struct.unpack_from("<HH", out, p_off)
                    # Decode initial addend
                    S = (hw1 >> 10) & 1
                    imm10 = hw1 & 0x3FF
                    J1 = (hw2 >> 13) & 1
                    J2 = (hw2 >> 11) & 1
                    imm11 = hw2 & 0x7FF
                    I1 = (~J1 ^ S) & 1
                    I2 = (~J2 ^ S) & 1
                    addend = (S << 24) | (I1 << 23) | (I2 << 22) | (imm10 << 12) | (imm11 << 1)
                    if S:
                        addend -= 1 << 25
                    # AAELF32: SHT_REL R_ARM_THM_CALL / R_ARM_THM_JUMP24 already encode -4 addend
                    off = ((s_val & ~1) + addend) - p_va
                    if not (-(1 << 24) <= off < (1 << 24)):
                        raise ValueError(f"THM_CALL out of range for {sym['name']}: {off}")
                    assert (off & 1) == 0, f"Unaligned THM_CALL offset for {sym['name']}: {off}"
                    # Preserve BL (0xD000) vs B.W (0x9000)
                    is_bl = (hw2 & 0x4000) != 0
                    S = (off >> 24) & 1
                    I1 = (off >> 23) & 1
                    I2 = (off >> 22) & 1
                    J1 = (~I1 ^ S) & 1
                    J2 = (~I2 ^ S) & 1
                    hw1 = 0xF000 | (S << 10) | ((off >> 12) & 0x3FF)
                    hw2 = (0xD000 if is_bl else 0x9000) | (J1 << 13) | (J2 << 11) | ((off >> 1) & 0x7FF)
                    struct.pack_into("<HH", out, p_off, hw1, hw2)
                elif r_type == R_ARM_THM_PC8:
                    hw, = struct.unpack_from("<H", out, p_off)
                    addend = (hw & 0xFF) << 2
                    target = s_val + addend
                    assert (target & 3) == 0, f"Unaligned PC8 target 0x{target:08X}"
                    pc_aligned = (p_va + 4) & ~3
                    delta = target - pc_aligned
                    assert 0 <= delta <= 1020 and (delta & 3) == 0
                    struct.pack_into("<H", out, p_off, (hw & 0xFF00) | (delta >> 2))
                elif r_type == R_ARM_THM_JUMP11:
                    hw, = struct.unpack_from("<H", out, p_off)
                    off = (s_val & ~1) - (p_va + 4)
                    assert -2048 <= off <= 2046 and (off & 1) == 0
                    struct.pack_into("<H", out, p_off, (hw & 0xF800) | ((off >> 1) & 0x7FF))
                elif r_type == R_ARM_THM_JUMP8:
                    hw, = struct.unpack_from("<H", out, p_off)
                    off = (s_val & ~1) - (p_va + 4)
                    assert -256 <= off <= 254 and (off & 1) == 0
                    struct.pack_into("<H", out, p_off, (hw & 0xFF00) | ((off >> 1) & 0xFF))
                else:
                    raise AssertionError(
                        f"Unhandled ARM relocation type {r_type} for {sym['name']!r} at 0x{p_va:08X}"
                    )
        elif s["type"] == SHT_RELA and s["info"] in sec_va:
            raise AssertionError(f"Unexpected SHT_RELA section {s['name']}")

    thumb_ranges: list[tuple[int, int]] = []
    for s in alloc_secs:
        if not s["name"].startswith(".text"):
            continue
        sec_start = sec_va[s["idx"]]
        sec_end = sec_start + s["size"]
        marks = sorted(mapping_syms.get(s["idx"], []))
        if not marks:
            thumb_ranges.append((sec_start, sec_end))
            continue
        for idx, (m_va, m_kind) in enumerate(marks):
            if m_kind == "$t":
                r_end = marks[idx + 1][0] if idx + 1 < len(marks) else sec_end
                if r_end > m_va:
                    thumb_ranges.append((m_va, r_end))

    return bytes(out), sym_addr, func_syms, thumb_ranges


def apply_patch(buf: bytearray, va: int, expected: bytes, new: bytes, desc: str) -> None:
    off = va - BASE
    actual = bytes(buf[off : off + len(expected)])
    if actual != expected:
        raise AssertionError(
            f"Patch mismatch at 0x{va:08X} ({desc}): expected {expected.hex(' ')}, got {actual.hex(' ')}"
        )
    assert len(expected) == len(new)
    buf[off : off + len(new)] = new
    print(f"  0x{va:08X}: {expected.hex(' ')} -> {new.hex(' ')}  | {desc}")


def frame_delta_bytes(data: bytes, va: int) -> int:
    """Compute bytes subtracted from SP by a Thumb push {..} [sub sp, #imm] prologue."""
    off = va - BASE
    hw1, hw2 = struct.unpack_from("<HH", data, off)
    assert (hw1 & 0xFE00) == 0xB400, f"Expected Thumb PUSH at 0x{va:08X}, got 0x{hw1:04X}"
    nregs = bin(hw1 & 0xFF).count("1") + ((hw1 >> 8) & 1)
    delta = nregs * 4
    if (hw2 & 0xFF80) == 0xB080:
        delta += (hw2 & 0x7F) * 4
    return delta


def main() -> None:
    stage1 = "--stage1" in sys.argv[1:]
    out_bin = OUT_BIN_STAGE1 if stage1 else OUT_BIN_MOD
    build_rev = b"K31_STG1_11" if stage1 else b"K31_MOD_v11"
    print(f"=== Target: {out_bin.name} (stage1={stage1}, rev={build_rev.decode()}) ===")

    stock = STOCK_BIN.read_bytes()
    stock_sha = hashlib.sha256(stock).hexdigest()
    stock_sum = sum(stock) & 0xFFFF
    assert len(stock) == EXPECTED_STOCK_SIZE
    assert stock_sum == EXPECTED_STOCK_SUM16
    assert stock_sha == EXPECTED_STOCK_SHA256
    print(f"Stock verified: {len(stock)} B, sum16=0x{stock_sum:04X}, sha256={stock_sha[:16]}...")

    compile_mod(stage1)
    print("\n=== Linking k31_mod.o at 0x%08X ===" % PAYLOAD_VA)
    payload, syms, func_syms, thumb_ranges = link_elf(MOD_O, PAYLOAD_VA)
    print(f"Linked payload size: {len(payload)} bytes (ends at 0x{PAYLOAD_VA + len(payload):08X})")

    if stage1:
        required = [
            "k31_boot_init_hook",
            "k31_ota_entry",
            "k31_key_release_hook",
            "k31_fn_q_entry",
        ]
    else:
        required = [
            "k31_boot_init_hook",
            "k31_ota_entry",
            "k31_mouse_report_hook",
            "k31_touchbar_hid_hook",
            "k31_tp_gesture_hook",
            "k31_iphone_os_hook",
            "k31_send_kbd_report",
            "k31_conn_param_hook",
            "k31_gatt_2a04_hook",
            "k31_gatt_name_hook",
            "k31_adv_name_hook",
            "k31_key_release_hook",
            "k31_fn_q_entry",
        ]
    print("\n=== Exported hook entry points ===")
    for name in required:
        assert name in syms, f"Missing symbol {name}"
        print(f"  {name:24s} = 0x{syms[name]:08X}")

    buf = bytearray(stock)
    assert len(buf) <= PAYLOAD_OFF
    buf.extend(b"\xFF" * (PAYLOAD_OFF - len(buf)))
    buf.extend(payload)
    while len(buf) % 4 != 0:
        buf.append(0xFF)

    print("\n=== Applying hooks & patches ===")
    # 1. Reserve 128 B SRAM at 0x20006678..0x200066F7 by lowering heap end
    apply_patch(
        buf, 0x10009C40, bytes.fromhex("f8 66 00 20"), struct.pack("<I", 0x20006678),
        "Reserve 128 B SRAM (heap end 0x200066F8 -> 0x20006678)"
    )
    # 2. Boot init hook
    apply_patch(
        buf, 0x10009ACA, bytes.fromhex("fc f7 fb fb"), encode_thumb_bl(0x10009ACA, syms["k31_boot_init_hook"]),
        "boot_init -> k31_boot_init_hook"
    )
    # 3. Live config opcodes 0x30..0x35 on FF01 (hook at 0x10009D76 — target of all B/BNE exits!)
    apply_patch(
        buf, 0x10009D76, bytes.fromhex("00 bf 00 bf"), encode_thumb_bl(0x10009D76, syms["k31_ota_entry"]),
        "OTA dispatcher fallback -> k31_ota_entry"
    )
    bl_hooks = [
        (0x10009ACA, "k31_boot_init_hook"),
        (0x10009D76, "k31_ota_entry"),
    ]
    if not stage1:
        # 4. Optional touchpad mouse report pointer speed multiplier (1.00x pass-through by default)
        apply_patch(
            buf, 0x1000E330, bytes.fromhex("01 f0 b0 fb"), encode_thumb_bl(0x1000E330, syms["k31_mouse_report_hook"]),
            "tp mouse report send -> k31_mouse_report_hook"
        )
        # 5. macOS & iPhone Duo multi-finger touchpad gestures
        apply_patch(
            buf, 0x1000DC2E, bytes.fromhex("fa f7 35 f9"), encode_thumb_bl(0x1000DC2E, syms["k31_tp_gesture_hook"]),
            "tp gesture read -> k31_tp_gesture_hook"
        )
        # 5. iPhone -> iPad touchpad mode (OFF by default in v2 config)
        apply_patch(
            buf, 0x10006168, bytes.fromhex("01 f0 a9 fe"), encode_thumb_bl(0x10006168, syms["k31_iphone_os_hook"]),
            "iPhone OS TP init -> k31_iphone_os_hook"
        )
        # 5b. Capacitive Touch Bar (13 printed zones: Esc, F1..F12 in 0x1000D38C -> 26 press/release calls)
        for va, exp in [
            (0x1000D498, "f9 f7 6c f8"),
            (0x1000D4AE, "f9 f7 61 f8"),
            (0x1000D522, "f9 f7 27 f8"),
            (0x1000D538, "f9 f7 1c f8"),
            (0x1000D5AA, "f8 f7 e3 ff"),
            (0x1000D5C0, "f8 f7 d8 ff"),
            (0x1000D632, "f8 f7 9f ff"),
            (0x1000D648, "f8 f7 94 ff"),
            (0x1000D6BA, "f8 f7 5b ff"),
            (0x1000D6D0, "f8 f7 50 ff"),
            (0x1000D742, "f8 f7 17 ff"),
            (0x1000D758, "f8 f7 0c ff"),
            (0x1000D804, "f8 f7 b6 fe"),
            (0x1000D81A, "f8 f7 ab fe"),
            (0x1000D88C, "f8 f7 72 fe"),
            (0x1000D8A2, "f8 f7 67 fe"),
            (0x1000D914, "f8 f7 2e fe"),
            (0x1000D92A, "f8 f7 23 fe"),
            (0x1000D99C, "f8 f7 ea fd"),
            (0x1000D9B2, "f8 f7 df fd"),
            (0x1000DA24, "f8 f7 a6 fd"),
            (0x1000DA3A, "f8 f7 9b fd"),
            (0x1000DAAC, "f8 f7 62 fd"),
            (0x1000DAC2, "f8 f7 57 fd"),
            (0x1000DB16, "f8 f7 2d fd"),
            (0x1000DB2C, "f8 f7 22 fd"),
        ]:
            apply_patch(
                buf, va, bytes.fromhex(exp), encode_thumb_bl(va, syms["k31_touchbar_hid_hook"]),
                "touchbar Esc/F1-F12 send -> k31_touchbar_hid_hook"
            )
            bl_hooks.append((va, "k31_touchbar_hid_hook"))

        # 6. Physical keyboard report sender hooks (Option/Cmd swap, leaves gesture shortcuts untouched)
        for va, exp in [
            (0x10005238, "01 f0 9c f9"),
            (0x10005246, "01 f0 95 f9"),
            (0x10005284, "01 f0 76 f9"),
            (0x10005292, "01 f0 6f f9"),
            (0x10005312, "01 f0 2f f9"),
            (0x10005320, "01 f0 28 f9"),
        ]:
            apply_patch(
                buf, va, bytes.fromhex(exp), encode_thumb_bl(va, syms["k31_send_kbd_report"]),
                "physical kbd send -> k31_send_kbd_report"
            )
            bl_hooks.append((va, "k31_send_kbd_report"))
        # Disable stock per-OS E3/E6 pre-swap so k31_send_kbd_report cleanly controls it live
        apply_patch(
            buf, 0x1000B8B6, bytes.fromhex("57 48"), encode_thumb_b16(0x1000B8B6, 0x1000B8DC),
            "E3 always emits LGUI bit 0x08 (swapped live by k31_send_kbd_report)"
        )
        apply_patch(
            buf, 0x1000B8EA, bytes.fromhex("4a 48"), encode_thumb_b16(0x1000B8EA, 0x1000B910),
            "E6 always emits RAlt bit 0x40 (swapped live by k31_send_kbd_report)"
        )
        # 7. Lower BLE slave latency (live-configurable)
        apply_patch(
            buf, 0x10001B90, bytes.fromhex("09 f0 0c f9"), encode_thumb_bl(0x10001B90, syms["k31_conn_param_hook"]),
            "conn param update 1 -> k31_conn_param_hook"
        )
        apply_patch(
            buf, 0x10001BE4, bytes.fromhex("09 f0 e2 f8"), encode_thumb_bl(0x10001BE4, syms["k31_conn_param_hook"]),
            "conn param update 2 -> k31_conn_param_hook"
        )
        apply_patch(
            buf, 0x100042AA, bytes.fromhex("06 f0 cb fe"), encode_thumb_bl(0x100042AA, syms["k31_gatt_2a04_hook"]),
            "GATT 0x2A04 reply -> k31_gatt_2a04_hook"
        )
        # 8. Channel 3 ("WirelessKeyboard 3" + Fn+Q)
        apply_patch(
            buf, 0x100042F0, bytes.fromhex("06 f0 a8 fe"), encode_thumb_bl(0x100042F0, syms["k31_gatt_name_hook"]),
            "GATT 0x2A00 name -> k31_gatt_name_hook"
        )
        apply_patch(
            buf, 0x100045B8, bytes.fromhex("06 f0 dc fa"), encode_thumb_bl(0x100045B8, syms["k31_adv_name_hook"]),
            "ADV name -> k31_adv_name_hook"
        )
        bl_hooks.extend([
            (0x1000E330, "k31_mouse_report_hook"),
            (0x1000DC2E, "k31_tp_gesture_hook"),
            (0x10006168, "k31_iphone_os_hook"),
            (0x10001B90, "k31_conn_param_hook"),
            (0x10001BE4, "k31_conn_param_hook"),
            (0x100042AA, "k31_gatt_2a04_hook"),
            (0x100042F0, "k31_gatt_name_hook"),
            (0x100045B8, "k31_adv_name_hook"),
        ])

    apply_patch(
        buf, 0x1000BECC, bytes.fromhex("01 20 f8 70"), encode_thumb_bl(0x1000BECC, syms["k31_fn_q_entry"]),
        "normal key -> k31_fn_q_entry (Fn+Tab reset, 5x Fn+R rollback" + (")" if stage1 else ", Fn+Q -> Ch3)")
    )
    apply_patch(
        buf, 0x10008056, bytes.fromhex("fe f7 c5 ff"), encode_thumb_bl(0x10008056, syms["k31_key_release_hook"]),
        "key release -> k31_key_release_hook (debounce clear)"
    )
    bl_hooks.extend([
        (0x1000BECC, "k31_fn_q_entry"),
        (0x10008056, "k31_key_release_hook"),
    ])

    # 9. Build identifier in GATT 0x2A28
    apply_patch(
        buf, 0x10004464, b"K31_DEUK_02", build_rev,
        f"SW rev 0x2A28: K31_DEUK_02 -> {build_rev.decode()}"
    )

    # Audit A: ensure zero 16-bit B/Bcc or 32-bit BL in stock lands at va+2 of any 4-byte hook
    mid_targets = {va + 2 for va, _ in bl_hooks}
    bad_mid = []
    for off in range(0, len(stock) - 2, 2):
        hw, = struct.unpack_from("<H", stock, off)
        va = BASE + off
        tgt = None
        if (hw & 0xF800) == 0xE000:
            imm = hw & 0x7FF
            if imm & 0x400:
                imm -= 0x800
            tgt = va + 4 + (imm << 1)
        elif (hw & 0xF000) == 0xD000 and (hw & 0x0F00) not in (0x0E00, 0x0F00):
            imm = hw & 0xFF
            if imm & 0x80:
                imm -= 0x100
            tgt = va + 4 + (imm << 1)
        elif off <= len(stock) - 4:
            hw2, = struct.unpack_from("<H", stock, off + 2)
            tgt = decode_thumb_bl(va, hw, hw2)
        if tgt in mid_targets:
            bad_mid.append((hex(va), hex(tgt)))
    assert not bad_mid, f"Branches land inside 4-byte hook mid-instruction: {bad_mid}"
    print("\nBranch mid-hook audit: PASS (0 conflicts)")

    # Audit B: round-trip verify every patched BL hook site + push prologue
    for va, sym_name in bl_hooks:
        hw1, hw2 = struct.unpack_from("<HH", buf, va - BASE)
        tgt = decode_thumb_bl(va, hw1, hw2)
        want = syms[sym_name] & ~1
        assert tgt == want, f"Hook BL mismatch at 0x{va:08X} ({sym_name}): got 0x{tgt or 0:08X}, want 0x{want:08X}"
        t_hw1, = struct.unpack_from("<H", buf, tgt - BASE)
        assert (t_hw1 & 0xFE00) == 0xB400, (
            f"Hook target {sym_name} @ 0x{tgt:08X} does not start with PUSH (0x{t_hw1:04X})"
        )
    print(f"Hook-site BL round-trip & prologue audit: PASS ({len(bl_hooks)} hooks verified)")

    # Audit C: verify every internal BL in payload Thumb ranges lands on a defined STT_FUNC symbol + PUSH prologue
    internal_bls = []
    for r_start, r_end in thumb_ranges:
        va = r_start
        while va <= r_end - 4:
            hw1, hw2 = struct.unpack_from("<HH", buf, va - BASE)
            tgt = decode_thumb_bl(va, hw1, hw2)
            if tgt is not None:
                assert tgt in func_syms, (
                    f"Internal BL at 0x{va:08X} -> 0x{tgt:08X} does not match any STT_FUNC symbol"
                )
                t_hw1, = struct.unpack_from("<H", buf, tgt - BASE)
                assert (t_hw1 & 0xFE00) == 0xB400, (
                    f"Internal BL target 0x{tgt:08X} ({func_syms[tgt]}) does not start with PUSH (0x{t_hw1:04X})"
                )
                internal_bls.append((va, tgt, func_syms[tgt]))
                va += 4
            else:
                va += 2
    assert internal_bls, "Expected internal BL instructions in payload"
    # Explicitly assert the two inline-asm cross-symbol stubs
    ota_stub_targets = [tgt for va, tgt, _ in internal_bls if syms["k31_ota_entry"] & ~1 <= va < (syms["k31_ota_entry"] & ~1) + 12]
    assert ota_stub_targets == [syms["k31_ota_hook"] & ~1], (
        f"k31_ota_entry BL targets mismatch: {[hex(x) for x in ota_stub_targets]} vs 0x{syms['k31_ota_hook'] & ~1:08X}"
    )
    fnq_stub_targets = [tgt for va, tgt, _ in internal_bls if syms["k31_fn_q_entry"] & ~1 <= va < (syms["k31_fn_q_entry"] & ~1) + 26]
    assert fnq_stub_targets == [syms["k31_normal_key_hook"] & ~1], (
        f"k31_fn_q_entry BL targets mismatch: {[hex(x) for x in fnq_stub_targets]} vs 0x{syms['k31_normal_key_hook'] & ~1:08X}"
    )
    print(f"Internal BL & symbol prologue audit: PASS ({len(internal_bls)} BL instructions verified)")

    # Audit D: AAPCS 8-byte stack alignment check on stock caller frames and naked entry stubs
    ota_caller_frame = frame_delta_bytes(stock, 0x10009C50)
    key_caller_frame = frame_delta_bytes(stock, 0x1000B5F8)
    tp_caller_frame = frame_delta_bytes(stock, 0x1000D38C)
    ota_stub_va = syms["k31_ota_entry"] & ~1
    fnq_stub_va = syms["k31_fn_q_entry"] & ~1
    ota_stub_frame = frame_delta_bytes(buf, ota_stub_va)
    fnq_stub_frame = frame_delta_bytes(buf, fnq_stub_va)
    assert ota_caller_frame % 8 == 0, f"OTA caller frame not 8B-aligned: {ota_caller_frame}"
    assert key_caller_frame % 8 == 0, f"Key caller frame not 8B-aligned: {key_caller_frame}"
    assert tp_caller_frame % 8 == 0, f"Touchpad/TouchBar caller frame not 8B-aligned: {tp_caller_frame}"
    assert ota_stub_frame % 8 == 0, f"k31_ota_entry frame not 8B-aligned: {ota_stub_frame} B"
    assert fnq_stub_frame % 8 == 0, f"k31_fn_q_entry frame not 8B-aligned: {fnq_stub_frame} B"
    print(
        f"AAPCS 8-byte stack alignment audit: PASS "
        f"(caller frames {ota_caller_frame}B/{key_caller_frame}B/{tp_caller_frame}B, stubs {ota_stub_frame}B/{fnq_stub_frame}B)"
    )

    out = bytes(buf)
    out_bin.write_bytes(out)
    out_sum = sum(out) & 0xFFFF
    out_sha = hashlib.sha256(out).hexdigest()
    print(f"\nOutput: {out_bin}")
    print(f"Size:   {len(out)} bytes (0x{len(out):X})")
    print(f"sum16:  0x{out_sum:04X} ({out_sum})")
    print(f"SHA256: {out_sha}")

    # Re-disassemble every hook site + aligned entry stubs
    dis.DATA = out
    print("\n=== Re-disassembly verification ===")
    print_sites = [va for va, _ in bl_hooks]
    if not stage1:
        print_sites.extend([0x1000B8B6, 0x1000B8EA])
    for va in sorted(set(print_sites)):
        print(" ", dis.disasm(va, va + 4)[0])
    print("\n--- k31_ota_entry ---")
    for l in dis.disasm(ota_stub_va, ota_stub_va + 12):
        print(" ", l)
    print("\n--- k31_fn_q_entry ---")
    for l in dis.disasm(fnq_stub_va, fnq_stub_va + 28):
        print(" ", l)


if __name__ == "__main__":
    main()
