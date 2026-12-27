# Doohoeek Mini Foldable Keyboard (K31 / PixArt PAR2860QN) Firmware & Tools

PYTHON ?= python3
CLANG ?= clang
SWIFTC ?= swiftc

STOCK_BIN := firmware/stock/K31_DEUK_02_backup.bin
MOD_BIN := firmware/releases/K31_MOD_11.bin

SWIFT_TOOLS := \
	studio/k31_ble_bridge \
	tools/ble/ota_flash \
	tools/ble/preflight_0x27 \
	tools/ble/scan_probe \
	tools/ble/bat_diag \
	tools/ble/restore_bank1

.PHONY: all build tools test studio verify-stock clean test-ios

all: build tools

## Build K31_MOD_11.bin custom firmware image
build: $(MOD_BIN)

$(MOD_BIN): firmware/src/k31_mod.c firmware/src/build_k31_mod.py firmware/src/thumb_disasm.py $(STOCK_BIN)
	$(PYTHON) firmware/src/build_k31_mod.py
	rm -f firmware/src/k31_mod.o

## Compile macOS CoreBluetooth CLI tools and Studio BLE bridge
tools: $(SWIFT_TOOLS)

studio/k31_ble_bridge: studio/k31_ble_bridge.swift
	$(SWIFTC) -O -framework CoreBluetooth -framework Foundation $< -o $@

tools/ble/%: tools/ble/%.swift
	$(SWIFTC) -O -framework CoreBluetooth -framework Foundation $< -o $@

## Run host C unit tests (ASan + UBSan), Swift CLI self-tests, and stock OTA audit
test:
	$(CLANG) -Wall -Wextra -Werror -fsanitize=address,undefined -DK31_HOST_TEST -DK31_STAGE1_ONLY=0 \
		firmware/src/test_k31_mod_host.c -o test_mod
	./test_mod
	$(CLANG) -Wall -Wextra -Werror -fsanitize=address,undefined -DK31_HOST_TEST -DK31_STAGE1_ONLY=1 \
		firmware/src/test_k31_mod_host.c -o test_mod
	./test_mod
	rm -f test_mod
	$(MAKE) studio/k31_ble_bridge tools/ble/ota_flash
	./studio/k31_ble_bridge --self-test
	./tools/ble/ota_flash --self-test
	$(PYTHON) -B firmware/src/audit_stock_ota.py

## Run the iOS app's tests, which drive firmware/src/k31_mod.c, in a simulator
IOS_SIM ?= iPhone Duo
test-ios:
	cmp LICENSE.md ios/K31Studio/Resources/LICENSE.md
	xcodebuild test -quiet -project ios/K31Studio.xcodeproj -scheme K31Studio \
		-destination 'platform=iOS Simulator,name=$(IOS_SIM)'

## Verify stock backup and release checksums
verify-stock:
	cd firmware/stock && shasum -a 256 -c SHA256SUMS.txt
	cd firmware/releases && shasum -a 256 -c SHA256SUMS.txt

## Launch K31 Studio web configurator (macOS)
studio: studio/k31_ble_bridge
	$(PYTHON) studio/k31_studio_server.py

clean:
	rm -f firmware/src/k31_mod.o test_mod $(SWIFT_TOOLS)
	rm -rf *.dSYM
