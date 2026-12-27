# K31 Keyboard: Custom Firmware and Studio

<a href="https://buymeacoffee.com/thalatamsainath"><img src="https://cdn.buymeacoffee.com/buttons/v2/default-yellow.png" alt="Buy Me a Coffee" height="45"></a>

**Get the keyboard:** [Doohoeek Mini Bluetooth Keyboard with Trackpad on Amazon UK](https://www.amazon.co.uk/dp/B0HFVPCQ43)

Custom firmware and configuration apps for the **Doohoeek Mini Foldable Bluetooth Keyboard with Trackpad** (board `K31`, PixArt `PAR2860QN`).

It adds Mac and iPhone trackpad gestures, pinch to zoom, a programmable Touch Bar, steadier scrolling and a third Bluetooth channel. Everything is adjustable over Bluetooth, and you can return to the original firmware at any time.

> [!WARNING]
> **Flashing firmware can permanently disable your keyboard. You do this at your own risk.**
> - **Only for board `K31`** with stock firmware `K31_DEUK_02` (checksum `0xD0F3`). Other keyboards use the same chip with different wiring, and this firmware can stop them from connecting. Sellers can change the hardware without changing the listing, so check yours first.
> - **There is no USB recovery.** The USB-C port only charges. The original firmware in the keyboard's second memory bank is your only way back.
> - **Always install from the original firmware**, never over another custom build, so that copy is preserved. K31 Studio for iOS does this for you.

## Features

- **Trackpad gestures:** separate, programmable gestures for Mac and iPhone, chosen automatically. Each can send a keyboard shortcut, a media key or a mouse button.
- **Pinch to zoom** on Mac and iPhone.
- **Touch Bar:** all 13 touch zones above the trackpad (`Esc`, `F1`–`F12`) can be reassigned on iPhone.
- **Steadier scrolling:** even steps instead of the trackpad's uneven ones, set separately for Mac, iPhone up/down and iPhone sideways.
- **Pointer speed** from 1× to 4×.
- **Third Bluetooth channel** on `Fn + Q`.
- **Option/Command swap** for Apple's key order.
- **Shorter wake delay**, where the connected device allows it.
- **Easy return to the original firmware:** press `Fn + R` five times quickly, or use K31 Studio.

`Fn + Tab` resets this project's settings. Bluetooth pairings are kept.

## Install

### From an iPhone or iPad

You need Xcode 27.1 or later and a device with iOS 26 or later.

1. Open `ios/K31Studio.xcodeproj` and choose your team under **Signing & Capabilities**.
2. Run the app on your device, and pair `WirelessKeyboard` in **Settings → Bluetooth**.
3. Open **Firmware Update**, run the pre-flight test, then install.

The app checks the image, the battery and the keyboard before writing. It restarts into the original firmware first, and can back up and restore your settings.

The simulator has no Bluetooth. Use **Try Without a Keyboard** there.

### From a Mac

You need the Xcode Command Line Tools and Python 3.9 or later. Run these in Terminal and allow Bluetooth access.

```sh
make tools
./tools/ble/scan_probe          # shows your keyboard's UUID, firmware and checksum
UUID="<your keyboard's UUID>"
```

If the keyboard already runs a custom build, return to the original firmware first:

```sh
./studio/k31_ble_bridge --uuid "$UUID" --rollback
```

Check that the keyboard accepts the image. This writes nothing:

```sh
./tools/ble/ota_flash firmware/releases/K31_MOD_11.bin --dry-run --uuid "$UUID" \
  --expected-current-rev K31_DEUK_02 --expected-current-sum16 0xD0F3
```

Then install it by running the same command with `--confirm-flash` in place of `--dry-run`. Keep the keyboard unfolded and nearby until it finishes.

## Configure

Use the iOS app, or run the web version on a Mac:

```sh
make studio     # opens http://127.0.0.1:8765
```

**Try** or **Apply** changes take effect at once but are lost when the keyboard restarts. **Save** keeps them.

### Scrolling on a Mac

macOS speeds up scrolling from the K31 as it would for a mouse wheel. To turn that off for this keyboard only, until it next reconnects:

```sh
hidutil property --matching '{"VendorID":0x21CE,"ProductID":0xB907}' --set '{"HIDMouseScrollAcceleration":0}'
```

Set it to `20480` for the macOS default. Then adjust **Scroll Step** to taste.

### Measuring the connection

`./studio/k31_ble_bridge --rates 20` shows the actual Bluetooth interval and trackpad report rate. Keep a finger moving on the trackpad while it runs.

## Build and test

```sh
make verify-stock   # check the firmware files against their checksums
make build          # rebuild the firmware from source
make test           # firmware unit tests, tool self-tests and binary audit
make test-ios       # iOS app tests; set IOS_SIM to choose a simulator
```

The iOS tests run the app's commands against the real firmware source.

| Folder | Contents |
|---|---|
| `firmware/src` | Firmware modification in C, build script, audits and tests |
| `firmware/releases` | Ready-to-install firmware |
| `firmware/stock` | Original firmware, needed to build |
| `ios` | K31 Studio for iPhone, iPhone Duo and iPad |
| `studio` | K31 Studio for the web, and its Mac Bluetooth helper |
| `tools` | Mac flashing, diagnostic and recovery tools |
| `docs` | [How the firmware works](docs/ARCHITECTURE.md) and [recovery and lessons learned](docs/RECOVERY_AND_LESSONS.md) |

## License

[PolyForm Noncommercial 1.0.0](LICENSE.md). You may use, change and share this project for noncommercial purposes. Commercial use needs separate permission.

The keyboard manufacturer's firmware is not covered by this license. See [NOTICE.md](NOTICE.md).

## Credits

PixArt update protocol references: [fwupd](https://github.com/fwupd/fwupd) and [hnsol/nillkin-cube-pocket-ota](https://github.com/hnsol/nillkin-cube-pocket-ota).
