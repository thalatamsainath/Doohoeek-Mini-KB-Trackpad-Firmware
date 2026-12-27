# K31 Firmware Architecture & Memory Map

Technical reference for the Doohoeek Mini Foldable Keyboard (`K31_DEUK_02`, PixArt `PAR2860QN-GNLE`, SDK `PXI_2860_LIB_V_1_4_7_C`).

---

## 1. Dual-Bank SPI Flash Layout

The PAR2860QN executes in place (XIP) from internal SPI flash mapped at `0x10000000`, with a ROM bootloader selecting between two application banks using the boot header at SPI offset `0x00000040`:

| SPI Flash Offset | Size | Purpose |
|---|---|---|
| `0x00000000` | `0x40` | Boot ROM / chip header |
| `0x00000040` | `0x1C0` | Dual-bank boot descriptor table (`Bank 0` / `Bank 1` metadata, sizes, `sum16`, active bank) |
| `0x00000200` | `0x1000` (4 KB) | **K31 Mod NVRAM config sector** (schema v7, 96-byte struct + CRC-16/CCITT) |
| `0x00002000` | `0x3F000` (~252 KB) | **Bank 0** (active OTA target when running from Bank 1) |
| `0x00041000` | `0x3F000` (~252 KB) | **Bank 1** (stock factory bank `K31_DEUK_02`, `69,972 B`, `sum16 = 0xD0F3`) |

> **Critical rule:** Normal BLE OTA (`0x27` → data → `0x18`) always writes to the **inactive** bank and flips the boot header to point to it. Always initiate a new custom firmware flash while booted in stock so stock remains preserved in the opposite bank.

---

## 2. SRAM & Code Placement (`K31_MOD_11`)

Stock firmware ends at XIP address `0x10011154` (size `0x11154` = `69,972 B`). The mod appends its compiled Thumb-1/2 C payload at `0x10011200`:

- **Appended code base:** `0x10011200` (4-byte aligned, built via `clang --target=thumbv6m-none-eabi -Os -fno-builtin`)
- **Mod SRAM block:** `0x20006678 .. 0x200066F7` (128 bytes in verified unused SRAM tail)
  - Live `k31_config_t` cache
  - `rollback_armed` flag & `fn_r_count` / timestamp debounce state
  - Live gesture / connection diagnostics counters
- **Stock runtime globals referenced:**
  - `0x20003A5F` (`REG_RUNNING_BANK`): bank index booted at startup (cached by ROM)
  - `0x200039C8`: OTA bank state struct & pointer to boot table
  - `0x20003020`: ADC battery ring buffer (`_bat_queue`)

---

## 3. Hook Table

All binary patches are generated deterministically by `firmware/src/build_k31_mod.py` and verified by built-in Thumb disassembly audits:

| Stock Address | Hook Entry | Purpose |
|---|---|---|
| `0x10009D76` | `k31_ota_entry` | Intercepts custom `FF01` opcodes (`0x30`–`0x35`) on the stock OTA dispatcher exit path; passes all 10 stock OTA opcodes through untouched. |
| `0x1000BECC` | `k31_fn_q_entry` | Intercepts Fn key combos (`Fn+R` ×5 rollback, `Fn+Tab` config reset, `Fn+Q` channel 3 when enabled). |
| `0x10006168` | `k31_iphone_os_hook` | Keeps iPhone in mouse+gesture mode (`0x59`), guarding against iOS BLE HID disconnects. |
| `0x1000D498..0x1000DB2C` | `k31_touchbar_hid_hook` | Intercepts the 26 press/release calls for the 13 printed capacitive Touch Bar zones (`Esc`, `F1`–`F12`) on iPhone Duo (`REG_SYSTEM_TYPE == 4`). |
| `0x1000DC2E` | `k31_tp_gesture_hook` | Stepped 2-finger Pinch-to-Zoom (`0x09`/`0x0A`), single-fire `0x41`→`0x42` swipe latch, and macOS / iPhone Duo gesture dispatcher (leaves `0x01` move & `0x0B`/`0x0C` tap-to-click untouched). |
| `0x1000E330` | `k31_mouse_report_hook` | Optional 12-bit signed mouse `dx`/`dy` pointer speed multiplier (`1.00×` stock pass-through by default). On iPhone, also evens out sideways scroll (AC Pan): the touchpad reports `5..8` counts at any swipe speed, so each report becomes a fixed step. On Mac, and on iPhone up/down if chosen, scroll reports become fixed steps too. |

All trampoline entries push an **even number of registers** (`push {r0, r1, r2, r3, r4, lr}` = 24 bytes) to preserve ARM AAPCS 8-byte stack alignment before calling compiled C.

---

## 4. Per-OS HID Report Maps (Stock Behavior)

At BLE connect, the stock firmware reads the host's Device Information Service (`0x2A50` PnP ID and `0x2A24` Model Number) and selects one of four HID report maps:

- **Windows:** Full Precision Touchpad (PTP)
- **iPad (`iP…` but not `iPh…`):** Multi-touch digitizer map (native iPadOS gestures work out of the box)
- **Android / default:** Standard touchpad
- **macOS (`Ma…`), iPhone (`iPh…`), Google:** Keyboard + relative mouse + consumer control only

Because macOS and iPhone receive the mouse-only HID map (while the I2C touchpad controller `0x33` still runs in hardware gesture-recognition mode `reg 0x72 = 0x59`), the mod implements separate **macOS** (`REG_SYSTEM_TYPE == 3`) and **iPhone Duo / iOS** (`REG_SYSTEM_TYPE == 4`) multi-finger gesture profiles in firmware — emitting standard keyboard hotkey chords, 8-button Mouse HID events (`Mod = 0xFE`, `Report ID 2` via `0x1000FA94`), or 16-bit Consumer Control HID events (`Mod = 0xFF`, `Report ID 3`, report index `7`: `AC Home` `0x0223`, `Eject` `0x00B8` virtual keyboard toggle, `Globe` `0x029D`, `AC Search` `0x0221`, and media/volume/brightness controls).

---

## 5. NVRAM Config Schema (Version 7)

Stored at SPI flash offset `0x00000200` (96 bytes = 6 × 16-byte pages `0..5`, with live status on page `6`, little-endian):

| Offset | Size | Field | Default |
|---:|---:|---|---|
| `0x00` | 4 | `magic` (`"K31M"`) | `0x4B33314D` |
| `0x04` | 1 | `version` | `7` (converts saved 64-byte v2 (07B), v4, v5 and v6 configs) |
| `0x05` | 1 | `flags` | `0x3D` (`FLAG_MAC_GESTURES \| FLAG_SWAP_ALT_CMD \| FLAG_CH3_ENABLED \| FLAG_IOS_GESTURES \| FLAG_IOS_TOUCHBAR`) |
| `0x06` | 1 | `slave_latency` | `5` (stock is `23`; range `0..23`) |
| `0x07` | 1 | `pointer_gain` | `4` (`1.00×` stock pass-through; `0.25×` steps `4..16`) |
| `0x08` | 24 | `gestures[12][2]` | macOS `[mod, key]` table (`0xFE` = Mouse Btn mask, `0xFF` = Consumer bit) |
| `0x20` | 24 | `ios_gestures[12][2]` | iPhone Duo / iOS `[mod, key]` table (`0xFE` = Mouse Btn mask, `0xFF` = Consumer bit) |
| `0x38` | 26 | `ios_touchbar[13][2]` | iPhone Duo capacitive Touch Bar (`0=Esc`, `1..12=F1..F12`) `[mod, key]` table |
| `0x52` | 4 | `mac_pinch[2][2]` | macOS 2F Pinch (`0=Pinch Out/Zoom In ⌘=`, `1=Pinch In/Zoom Out ⌘-`) |
| `0x56` | 4 | `ios_pinch[2][2]` | iPhone Duo / iOS 2F Pinch (`0=Pinch Out ⌘=`, `1=Pinch In ⌘-`; customizable to `⌥⌘=`/`⌥⌘-`) |
| `0x5A` | 1 | `ios_pan_speed` | `0` (= `2`); iPhone sideways scroll units per report `1..4`, `0xFF` = raw stock values. Ignored by `K31_MOD_09` |
| `0x5B` | 1 | `mac_scroll_step` | `0` (= `1`); Mac scroll units per report, both directions, `1..4`, anything else = raw. `K31_MOD_11`+ |
| `0x5C` | 1 | `ios_scroll_step` | `0` (= raw); iPhone up/down scroll units per report, `1..4`. `K31_MOD_11`+ |
| `0x5D` | 1 | `reserved1[1]` | `0` |
| `0x5E` | 2 | `crc16` | CRC-16/CCITT-FALSE over bytes `0x00..0x5D` (`94` B) |

**Saves finish in the background.** `0x32` and `0x33` reply at once. The stock write routine (`0x100089F0`) queues the change, copies the whole 4 KB sector to RAM, erases it, then rewrites it 32 bytes at a time. Restarting the keyboard before that ends can lose the config, so K31 Studio for iOS waits 12 seconds after a save before it restarts the keyboard. That figure is an estimate from the disassembly, not a measurement.

---

## 6. Custom `FF01` BLE Protocol (`0x30` – `0x35`)

After unlocking the stock OTA characteristic with `10 00` (reply `0e 02 10 00`), K31 Studio communicates using opcodes `0x30`–`0x35`:

| Opcode | Direction | Description |
|---|---|---|
| `0x30` | Read | Read one 16-byte page: `0`–`5` = live `K31Config` (96 B), `6` = live status (OS, channel, battery, last gesture, `last_slot` in byte 11; from `K31_MOD_11`, Bluetooth interval in 1.25 ms units in bytes 12–13, latency in 14, a wrapping mouse report count in 15). Schema v6 and older: config pages `0`–`3`, status page `4`. Any other page returns `0xFF` |
| `0x31` | Write | Update live `k31_config_t` fields (validates bounds; returns explicit error status on invalid args) |
| `0x32` | Write | Persist current live config to NVRAM sector `0x00000200` |
| `0x33` | Write | Reset live & NVRAM config to safe v7 defaults |
| `0x34` | Write | Switch active BLE host channel (`0`, `1`, or `2` if channel 3 is enabled) |
| `0x35 A5 5A` | Write | **Rollback arm & bank select:** verifies opposite bank metadata via ROM, switches boot header to the opposite of `REG_RUNNING_BANK` (idempotent across retries), and sets `rollback_armed = 1` |
| `0x35 5A A5` | Write | **Armed direct MCU reset:** triggers an immediate watchdog/NVIC reset *only* if `rollback_armed == 1` (avoids the stock `0x22` reset queue discard bug) |
