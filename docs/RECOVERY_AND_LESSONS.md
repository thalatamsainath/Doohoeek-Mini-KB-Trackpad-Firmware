# Recovery & Engineering Lessons (v01 → v07B)

This document summarizes the hardware/firmware pitfalls discovered while developing custom firmware for the Doohoeek K31 (`PAR2860QN-GNLE`) and the safeguards built into `v07B` and `ota_flash.swift` to prevent bricking.

---

## 1. Never Cross-Flash Another PAR2860 Keyboard's Firmware

Early in the investigation, a sister-board image (Nillkin Cube Pocket `B077T`) was test-flashed onto a K31. Although both boards use the `PAR2860QN`, their battery ADC divider pins differ. `B077T` read `0%` battery on K31 and dropped BLE connections within ~1.9 seconds of boot.

**Recovery:** Because the PAR2860 uses dual-bank flash, stock `K31_DEUK_02` was still intact in Bank 1 (`0x041000`). Using fast pre-armed CoreBluetooth connects (`tools/ble/restore_bank1.swift`), we read out the full 69,972-byte stock image (`K31_DEUK_02_backup.bin`, `sum16 = 0xD0F3`) and switched the boot header back to Bank 1.

---

## 2. Bugs Caught & Fixed Across v01 → v07

An early prototype (`K31_MOD_01`) broke the OTA command handler on one keyboard. Before flashing any further builds, every subsequent revision underwent independent offline binary audits, Thumb disassembly checks, and ASan+UBSan host unit tests.

| Defect | Root Cause | Fix in v07 |
|---|---|---|
| **Mid-instruction branch in OTA handler (v01)** | Patching `0x10009D74` with a 32-bit `BL` split an existing Thumb instruction so 12 stock exit branches landed in the middle of the new instruction, breaking BLE OTA/rollback. | Moved the OTA hook to `0x10009D76` where all 12 exit branches land cleanly on the start of the trampoline; added automated branch-target verification in `build_k31_mod.py`. |
| **ELF `R_ARM_THM_CALL` off-by-4 (v02)** | The custom Python ELF relocator subtracted `4` twice when computing Thumb-2 `BL` offsets, making two calls land 4 bytes early. | Fixed relocation math and added post-link disassembly verification against exact expected symbol addresses. |
| **AAPCS 8-byte stack misalignment (v03)** | `k31_ota_entry` and `k31_fn_q_entry` pushed 5 registers (20 bytes), entering compiled C 4 bytes off the required 8-byte AAPCS boundary. | Changed both trampolines to `push {r0, r1, r2, r3, r4, lr}` (24 bytes) and verified frame restoration in disassembly. |
| **Stale v1 NVRAM config re-enabling iPhone override (v03)** | A saved v1 config with `FLAG_IPHONE_IPAD` set would persist across upgrades even though the default changed to OFF. | Bumped `K31_CONFIG_VERSION` to `2` so legacy v1 NVRAM blobs are rejected and re-initialized to safe defaults. |
| **`Fn+Backspace` conflict (v01–v02)** | Using `Fn+Backspace` for mod config reset collided with stock Bluetooth bond clearing. | Moved mod config reset to **`Fn+Tab`**; stock `Fn+Backspace` is untouched. |
| **Stock `0x22` reset discarded on fresh session (v05)** | The stock reset queue starts with 0 slots until `0x27` initializes it; calling `0x35` then `0x22` could switch the boot bank without rebooting. | Added armed direct MCU reset `[0x35, 0x5A, 0xA5]`, which only executes after `[0x35, 0xA5, 0x5A]` succeeds. |
| **Retrying rollback toggled back to the mod bank (v05)** | Computing the target bank as `!header_bank` meant calling rollback twice without a reboot flipped Bank 1 → Bank 0. | Target bank is now computed as `!REG_RUNNING_BANK` (`0x20003A5F`), making repeated rollback calls idempotent. |
| **False-positive rollback & OTA verification (v04–v06)** | `0x23` reads the checksum from the boot header (which changes *before* reboot). Checking checksum alone could falsely report a successful reboot. | Both `k31_ble_bridge.swift` and `ota_flash.swift` now require an actual BLE disconnect, reconnect to the **same UUID**, and verification of both `0x2A28` (running software revision) and `0x23` (`sum16`). |
| **Optional Bank 1 protection in uploader (v06)** | `ota_flash --confirm-flash` could run without pinning the target UUID or verifying the running image was stock. | `--uuid`, `--expected-current-rev`, and `--expected-current-sum16` are now mandatory for `--confirm-flash`, and `0x18` requires an explicit 4-byte `18 00 00 00` ACK before reset. |
| **Stale rollback authorization & 4-finger tap double-trigger (v07 → v07B)** | Native OTA state changes needed to clear stale `rollback_armed` state, and 4-finger tap (`0x3F`/`0x40`) could trigger Spotlight twice on release. | `v07B` clears stale rollback authorization on native OTA state changes, rechecks bank/image metadata before reset, and maps `0x3F` once while passing `0x40` release through to stock (verified live on hardware). |

---

## 3. Hardware SWD Notes

The 4-hole header next to the `PAR2860QN` (`3.3V`, `ICE_DATA`, `ICE_CLK`, `GND`) did not respond to Raspberry Pi / Orange Pi `sysfsgpio` OpenOCD bit-banging (even pre-armed within ~1 ms of power-on), indicating either factory SWD lock/remapping or bit-bang timing limits. Consequently, **BLE OTA is the only proven read/write path**, which is why preserving stock in the opposite bank is non-negotiable.
