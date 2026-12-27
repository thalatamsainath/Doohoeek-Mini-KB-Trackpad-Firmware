#!/usr/bin/env python3
"""Static analyzer for PixArt PAR2801 firmware .bin images."""

import hashlib
import os
import re
import struct
import sys
from pathlib import Path

BASE_DIR = Path(__file__).resolve().parent.parent.parent / "firmware"

def decode_hid_report_descriptor(data: bytes) -> list[str]:
    """Minimal HID report descriptor item decoder."""
    lines = []
    i = 0
    indent = 0
    size_map = {0: 0, 1: 1, 2: 2, 3: 4}
    global_names = {
        0x0: "Usage Page",
        0x1: "Logical Minimum",
        0x2: "Logical Maximum",
        0x3: "Physical Minimum",
        0x4: "Physical Maximum",
        0x5: "Unit Exponent",
        0x6: "Unit",
        0x7: "Report Size",
        0x8: "Report ID",
        0x9: "Report Count",
        0xA: "Push",
        0xB: "Pop",
    }
    local_names = {
        0x0: "Usage",
        0x1: "Usage Minimum",
        0x2: "Usage Maximum",
        0x3: "Designator Index",
        0x4: "Designator Minimum",
        0x5: "Designator Maximum",
        0x7: "String Index",
        0x8: "String Minimum",
        0x9: "String Maximum",
        0xA: "Delimiter",
    }
    main_names = {
        0x8: "Input",
        0x9: "Output",
        0xA: "Collection",
        0xB: "Feature",
        0xC: "End Collection",
    }
    usage_pages = {
        0x01: "Generic Desktop",
        0x07: "Keyboard/Keypad",
        0x08: "LEDs",
        0x09: "Button",
        0x0C: "Consumer",
        0x0D: "Digitizer",
        0xFF00: "Vendor 0xFF00",
        0xFF01: "Vendor 0xFF01",
        0xFF02: "Vendor 0xFF02",
    }
    gd_usages = {
        0x01: "Pointer",
        0x02: "Mouse",
        0x06: "Keyboard",
        0x30: "X",
        0x31: "Y",
        0x38: "Wheel",
        0x80: "System Control",
    }
    coll_types = {0: "Physical", 1: "Application", 2: "Logical"}
    current_page = None
    while i < len(data):
        b = data[i]
        if b == 0xFE:
            break
        bsize = size_map[b & 0x03]
        btype = (b >> 2) & 0x03
        btag = (b >> 4) & 0x0F
        if i + 1 + bsize > len(data):
            lines.append(f"  [TRUNCATED at +{i}]")
            break
        raw = data[i : i + 1 + bsize]
        val_bytes = data[i + 1 : i + 1 + bsize]
        uval = int.from_bytes(val_bytes, "little", signed=False) if bsize else 0
        sval = int.from_bytes(val_bytes, "little", signed=True) if bsize else 0

        if btype == 0:  # Main
            name = main_names.get(btag, f"Main({btag:#x})")
            if btag == 0xC:
                indent = max(0, indent - 1)
                lines.append(f"{'  '*indent}{name}  ({raw.hex(' ')})")
            elif btag == 0xA:
                ctype = coll_types.get(uval, f"{uval:#x}")
                lines.append(f"{'  '*indent}{name} ({ctype})  ({raw.hex(' ')})")
                indent += 1
            else:
                flags = []
                flags.append("Const" if uval & 1 else "Data")
                flags.append("Var" if uval & 2 else "Arr")
                flags.append("Rel" if uval & 4 else "Abs")
                if uval & 8:
                    flags.append("Wrap")
                if uval & 0x20:
                    flags.append("NoPref")
                if uval & 0x40:
                    flags.append("Null")
                if uval & 0x80:
                    flags.append("Vol")
                lines.append(f"{'  '*indent}{name} ({','.join(flags)})  ({raw.hex(' ')})")
        elif btype == 1:  # Global
            name = global_names.get(btag, f"Global({btag:#x})")
            if btag == 0x0:
                current_page = uval
                desc = usage_pages.get(uval, f"0x{uval:02X}")
                lines.append(f"{'  '*indent}{name} ({desc})  ({raw.hex(' ')})")
            elif btag in (0x1, 0x2, 0x3, 0x4):
                lines.append(f"{'  '*indent}{name} ({sval})  ({raw.hex(' ')})")
            else:
                lines.append(f"{'  '*indent}{name} (0x{uval:X} / {uval})  ({raw.hex(' ')})")
        elif btype == 2:  # Local
            name = local_names.get(btag, f"Local({btag:#x})")
            if btag == 0x0 and current_page == 0x01 and uval in gd_usages:
                lines.append(f"{'  '*indent}{name} ({gd_usages[uval]})  ({raw.hex(' ')})")
            else:
                lines.append(f"{'  '*indent}{name} (0x{uval:X})  ({raw.hex(' ')})")
        else:
            lines.append(f"{'  '*indent}Reserved({raw.hex(' ')})")
        i += 1 + bsize
        # stop heuristics if we hit obvious non-descriptor padding at indent 0 after closing collection
        if indent == 0 and btype == 0 and btag == 0xC:
            # peek next byte: if it starts a new Usage Page (0x05/0x06), keep going
            if i < len(data) and data[i] in (0x05, 0x06):
                continue
            break
    return lines


def find_vector_tables(data: bytes) -> list[tuple[int, int, list[int]]]:
    """Scan for plausible ARM Cortex-M0 vector tables."""
    hits = []
    for off in range(0, min(len(data) - 64, 0x10000), 4):
        sp = struct.unpack_from("<I", data, off)[0]
        if not (0x20000000 <= sp <= 0x20014000 and (sp & 3) == 0):
            continue
        vecs = struct.unpack_from("<15I", data, off + 4)
        reset = vecs[0]
        nmi = vecs[1]
        hf = vecs[2]
        # Cortex-M0 has 0 for vectors 3..6 (MemManage, BusFault, UsageFault, Reserved)
        if not ((reset & 1) and (nmi & 1) and (hf & 1)):
            continue
        if reset > 0x00100000 or nmi > 0x00100000 or hf > 0x00100000:
            continue
        if not all(v == 0 or (v & 1 and v < 0x00100000) for v in vecs):
            continue
        # Ensure high correlation of base address
        nonzero = [v & ~1 for v in vecs if v != 0]
        if len(nonzero) >= 5 and max(nonzero) - min(nonzero) < 0x20000:
            hits.append((off, sp, list(vecs)))
    return hits


def analyze_file(path: Path) -> None:
    data = path.read_bytes()
    print("=" * 72)
    print(f"FILE: {path.name}")
    print(f"Size: {len(data):,} bytes (0x{len(data):X})")
    print(f"SHA-256: {hashlib.sha256(data).hexdigest()}")
    print(f"sum16: 0x{sum(data) & 0xFFFF:04X} ({sum(data) & 0xFFFF})")
    print(f"First 64 bytes:\n  {data[:32].hex(' ')}\n  {data[32:64].hex(' ')}")
    print(f"Last 64 bytes:\n  {data[-64:-32].hex(' ')}\n  {data[-32:].hex(' ')}")

    # Vector tables
    vts = find_vector_tables(data)
    print(f"\nCandidate Cortex-M0 Vector Tables ({len(vts)}):")
    for off, sp, vecs in vts[:5]:
        print(f"  offset 0x{off:05X}: SP=0x{sp:08X} Reset=0x{vecs[0]:08X} NMI=0x{vecs[1]:08X} HF=0x{vecs[2]:08X} SVC=0x{vecs[7]:08X} PendSV=0x{vecs[10]:08X} SysTick=0x{vecs[11]:08X}")
        # Check additional IRQ vectors
        irq_end = min(len(data), off + 4 + 48 * 4)
        irqs = struct.unpack_from(f"<{(irq_end - off - 4)//4}I", data, off + 4)
        valid_irqs = [v for v in irqs[15:] if v & 1 and v < 0x100000]
        if valid_irqs:
            print(f"    Min valid IRQ addr: 0x{min(valid_irqs) & ~1:08X}, Max: 0x{max(valid_irqs) & ~1:08X}")

    # Interesting ASCII strings
    strings = [m.group().decode("ascii") for m in re.finditer(rb"[\x20-\x7e]{4,}", data)]
    interesting_re = re.compile(
        r"PAR\d+|B077|K31|Nillkin|Cube|Pocket|Hailuck|PixArt|PXI|OTA|1\.0|MJNK|touch|pad|track|mouse|key|iic|i2c|azot|goodix|synap|elan|pix|ptp|fw|ver|boot|uart|swd|dbg|test|factory|read|dump|chk|crc|sum|hid|ble|gatt|wireless|BT|keyboard|model",
        re.I,
    )
    filtered = []
    seen = set()
    for s in strings:
        if interesting_re.search(s) and s not in seen:
            seen.add(s)
            filtered.append(s)
    print(f"\nInteresting ASCII strings ({len(filtered)} / {len(strings)} total):")
    for s in filtered[:100]:
        off = data.find(s.encode("ascii"))
        print(f"  0x{off:05X}: {s!r}")

    # GATT UUIDs FF00..FF03, 180A, 1812, 2A50
    print("\n16-bit UUID pattern hits (LE bytes):")
    for name, pat in [
        ("0xFF00 (svc)", b"\x00\xff"),
        ("0xFF01 (chr)", b"\x01\xff"),
        ("0xFF02 (chr)", b"\x02\xff"),
        ("0xFF03 (chr)", b"\x03\xff"),
        ("0x1812 (HID)", b"\x12\x18"),
        ("0x180A (DIS)", b"\x0a\x18"),
        ("0x2A50 (PnP)", b"\x50\x2a"),
        ("0x2A4B (RptMap)", b"\x4b\x2a"),
    ]:
        # Only report clustered occurrences (e.g. near other FF0x)
        offs = [m.start() for m in re.finditer(re.escape(pat), data)]
        print(f"  {name}: {len(offs)} hits")

    # Find FF00/FF01/FF02/FF03 clustered within 256 bytes
    ff00_offs = [m.start() for m in re.finditer(b"\x00\xff", data)]
    ff01_offs = [m.start() for m in re.finditer(b"\x01\xff", data)]
    ff02_offs = [m.start() for m in re.finditer(b"\x02\xff", data)]
    ff03_offs = [m.start() for m in re.finditer(b"\x03\xff", data)]
    clusters = []
    for o in ff00_offs:
        if (
            any(0 < x - o < 256 for x in ff01_offs)
            and any(0 < x - o < 256 for x in ff02_offs)
            and any(0 < x - o < 256 for x in ff03_offs)
        ):
            clusters.append(o)
    print(f"  FF00..FF03 tight clusters: {[hex(x) for x in clusters]}")

    # HID report descriptors
    print("\nHID Report Descriptor searches:")
    for name, pat in [
        ("Keyboard (05 01 09 06 A1 01)", b"\x05\x01\x09\x06\xa1\x01"),
        ("Mouse (05 01 09 02 A1 01)", b"\x05\x01\x09\x02\xa1\x01"),
        ("Consumer (05 0C 09 01 A1 01)", b"\x05\x0c\x09\x01\xa1\x01"),
        ("Digitizer (05 0D)", b"\x05\x0d"),
    ]:
        offs = [m.start() for m in re.finditer(re.escape(pat), data)]
        print(f"  {name}: {[hex(o) for o in offs]}")
        if name.startswith("Keyboard") and offs:
            for o in offs[:3]:
                print(f"  --- Decoded HID Report Descriptor starting at 0x{o:05X} ---")
                # Find end of concatenated descriptor by decoding until stop
                decoded = decode_hid_report_descriptor(data[o : o + 512])
                for line in decoded:
                    print(f"    {line}")


def main() -> None:
    paths = [Path(p) for p in sys.argv[1:]]
    if not paths:
        paths = sorted(BASE_DIR.rglob("*.bin"))
    for p in paths:
        analyze_file(p)


if __name__ == "__main__":
    main()
