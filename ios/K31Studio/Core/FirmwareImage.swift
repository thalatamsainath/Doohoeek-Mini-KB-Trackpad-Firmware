import CryptoKit
import Foundation

enum FirmwareImageError: LocalizedError, Equatable {
    case bundledImageMissing
    case bundledManifestMismatch
    case invalidSize(Int)
    case unalignedSize(Int)
    case invalidVectorTable
    case modifiedStockOtaRegion(String)
    case unsafeOtaDispatcherHook
    case invalidSoftwareRevision
    case stockRevisionDisallowed

    var errorDescription: String? {
        switch self {
        case .bundledImageMissing:
            String(localized: "The bundled K31_MOD_11 firmware image is missing from the app bundle.")
        case .bundledManifestMismatch:
            String(localized: "The bundled K31_MOD_11 firmware image failed its SHA-256 release manifest check.")
        case .invalidSize(let count):
            String(localized: "Rejected firmware image (\(count) bytes). Valid K31 images are between 69,972 and 258,048 bytes.")
        case .unalignedSize(let count):
            String(localized: "Rejected firmware image (\(count) bytes): image size must be a multiple of 4 bytes.")
        case .invalidVectorTable:
            String(localized: "Rejected firmware image: Cortex-M0 boot vector header does not match the K31 PAR2860 hardware.")
        case .modifiedStockOtaRegion(let region):
            String(localized: "Safety block: firmware image alters stock BLE OTA recovery code (\(region)). Refusing to flash.")
        case .unsafeOtaDispatcherHook:
            String(localized: "Safety block: firmware image OTA extension hook at 0x9D76 does not preserve stack frame integrity.")
        case .invalidSoftwareRevision:
            String(localized: "Rejected firmware image: missing or non-ASCII 0x2A28 software revision string.")
        case .stockRevisionDisallowed:
            String(localized: "Safety block: target image reports stock revision K31_DEUK_02. Use Return to Stock Firmware instead of overwriting the opposite bank.")
        }
    }
}

/// Verified PixArt PAR2860 firmware image ready for pre-flight testing or BLE OTA transfer.
/// Every instance has passed all 6 offline binary safety and stock-OTA-preservation audits.
struct FirmwareImage: Equatable, Sendable {
    static let minimumSize = 69_972
    static let maximumSize = 0x3F000 // 258,048 B per dual-bank slot
    static let expectedInitialMSP: UInt32 = 0x20006EF8
    static let expectedResetVector: UInt32 = 0x100000D9
    static let softwareRevisionOffset = 0x4464
    static let softwareRevisionLength = 11

    // Exact release manifest for K31_MOD_11.bin
    static let bundledName = "K31_MOD_11"
    static let bundledSize = 74_576
    static let bundledSum16: UInt16 = 0x2C4E
    static let bundledRevision = "K31_MOD_v11"
    static let bundledSHA256 = "76a7b1f11b3d3212a3314ec14dcb0a49f490526e8fad06d28fa9cc42d34d04ab"

    /// Byte-exact SHA-256 digests of all 7 stock BLE OTA code regions in `K31_DEUK_02_backup.bin`.
    private static let stockOtaRegions: [(start: Int, end: Int, sha256: String, label: String)] = [
        (0x4260, 0x4292, "a565893370b335975ed4629b538f35b9b3fd83abcd00908a0f7c9dc7d4ec9e4f", "FF01 read"),
        (0x447C, 0x453C, "b36dc5d73a8e4844791219a7fee80952323195a219598c2a8eb1d198eb434b68", "FF01/FF02 write"),
        (0x4EA4, 0x4ED2, "31b72014114cabadb3257a695d1823f18089bfa26217c713ba828cecfa9fb2f9", "Reply staging"),
        (0x6B8C, 0x6DF6, "59ae29ad15dff2975089239d82361fe8cf5a03ab62dd55b00b76ea296ea8bc08", "Native command handlers"),
        (0x9C50, 0x9D76, "1c71a016b996d87d03000d1f7a879b9ac4bd284ba4df9ea7aca8e535cf892a84", "Dispatcher before extension"),
        (0x9D7A, 0xA3BA, "fad9bff306dc1579edb3c84ce1510444b4ec301fe58df99b836e2aaa7b8531cb", "Dispatcher exit, OTA queue and reset"),
        (0xA9B4, 0xA9C4, "aec83442ddb9abe785af2ac8c5830cd7221955ec6ab496cce30818d4ac33ce3b", "Flash verify/commit ROM thunk"),
    ]

    let fileName: String
    let bytes: [UInt8]
    let sum16: UInt16
    let sha256Hex: String
    let softwareRevision: String
    let isBundledRelease: Bool

    init(data: Data, fileName: String = "K31_MOD_11.bin", isBundledRelease: Bool = false) throws {
        let raw = [UInt8](data)

        // Gate 1: Size & 4-byte alignment
        guard raw.count >= Self.minimumSize && raw.count <= Self.maximumSize else {
            throw FirmwareImageError.invalidSize(raw.count)
        }
        guard raw.count % 4 == 0 else {
            throw FirmwareImageError.unalignedSize(raw.count)
        }

        // Gate 2: Cortex-M0 vector table header (exact PAR2860 K31 boot vectors)
        let msp = Self.u32le(raw, 0)
        let reset = Self.u32le(raw, 4)
        guard msp == Self.expectedInitialMSP && reset == Self.expectedResetVector else {
            throw FirmwareImageError.invalidVectorTable
        }

        // Gate 3: Cryptographic byte-exact parity of all 7 stock BLE OTA regions
        for region in Self.stockOtaRegions {
            let slice = Data(raw[region.start..<region.end])
            let digest = SHA256.hash(data: slice).map { String(format: "%02x", $0) }.joined()
            guard digest == region.sha256 else {
                throw FirmwareImageError.modifiedStockOtaRegion(region.label)
            }
        }

        // Gate 4: OTA dispatcher fallback hook at 0x9D76 must either be stock NOPs (0xBF00, 0xBF00)
        // or a valid Thumb BL into >= 0x11200 whose naked entry stub saves/restores {r0..r4, lr/pc}.
        let hw0 = Self.u16le(raw, 0x9D76)
        let hw1 = Self.u16le(raw, 0x9D78)
        if !(hw0 == 0xBF00 && hw1 == 0xBF00) {
            guard let stub = Self.decodeThumbBL(offset: 0x9D76, hw1: hw0, hw2: hw1),
                  stub >= 0x11200,
                  stub + 12 <= raw.count,
                  Self.u16le(raw, stub) == 0xB51F,
                  Self.u16le(raw, stub + 2) == 0x4620,
                  Self.u16le(raw, stub + 4) == 0x4629,
                  let cTarget = Self.decodeThumbBL(
                      offset: stub + 6,
                      hw1: Self.u16le(raw, stub + 6),
                      hw2: Self.u16le(raw, stub + 8)
                  ),
                  cTarget >= 0x11200 && cTarget < raw.count,
                  Self.u16le(raw, stub + 10) == 0xBD1F,
                  Self.u16le(raw, 0x9D7A) == 0xE7A1
            else {
                throw FirmwareImageError.unsafeOtaDispatcherHook
            }
        }

        // Gate 5: Embedded 0x2A28 Software Revision string at 0x4464 (11 printable ASCII bytes != stock)
        let revSlice = raw[Self.softwareRevisionOffset..<(Self.softwareRevisionOffset + Self.softwareRevisionLength)]
        guard revSlice.allSatisfy({ $0 >= 0x20 && $0 <= 0x7E }),
              let rev = String(bytes: revSlice, encoding: .ascii),
              !rev.isEmpty
        else {
            throw FirmwareImageError.invalidSoftwareRevision
        }
        guard rev != KeyboardClient.stockRevision else {
            throw FirmwareImageError.stockRevisionDisallowed
        }

        // Gate 6: Checksums & bundled manifest verification
        let computedSum = Self.computeSum16(raw[...])
        let fullSHA = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        if isBundledRelease {
            guard raw.count == Self.bundledSize,
                  computedSum == Self.bundledSum16,
                  rev == Self.bundledRevision,
                  fullSHA == Self.bundledSHA256
            else {
                throw FirmwareImageError.bundledManifestMismatch
            }
        }

        self.fileName = fileName
        self.bytes = raw
        self.sum16 = computedSum
        self.sha256Hex = fullSHA
        self.softwareRevision = rev
        self.isBundledRelease = isBundledRelease
    }

    static func loadBundled(in bundle: Bundle = .main) throws -> FirmwareImage {
        if let url = bundle.url(forResource: bundledName, withExtension: "bin")
            ?? bundle.url(forResource: bundledName, withExtension: "bin", subdirectory: "Resources") {
            let data = try Data(contentsOf: url)
            return try FirmwareImage(data: data, fileName: "\(bundledName).bin", isBundledRelease: true)
        }
        throw FirmwareImageError.bundledImageMissing
    }

    static func computeSum16(_ slice: ArraySlice<UInt8>) -> UInt16 {
        var acc: UInt32 = 0
        for b in slice { acc = (acc &+ UInt32(b)) & 0xFFFF }
        return UInt16(acc)
    }

    private static func u16le(_ bytes: [UInt8], _ off: Int) -> UInt16 {
        UInt16(bytes[off]) | (UInt16(bytes[off + 1]) << 8)
    }

    private static func u32le(_ bytes: [UInt8], _ off: Int) -> UInt32 {
        UInt32(bytes[off])
            | (UInt32(bytes[off + 1]) << 8)
            | (UInt32(bytes[off + 2]) << 16)
            | (UInt32(bytes[off + 3]) << 24)
    }

    private static func decodeThumbBL(offset: Int, hw1: UInt16, hw2: UInt16) -> Int? {
        guard (hw1 & 0xF800) == 0xF000 && (hw2 & 0xD000) == 0xD000 else { return nil }
        let sign = Int((hw1 >> 10) & 1)
        let i1 = 1 ^ Int((hw2 >> 13) & 1) ^ sign
        let i2 = 1 ^ Int((hw2 >> 11) & 1) ^ sign
        let delta = (i1 << 23) | (i2 << 22) | (Int(hw1 & 0x3FF) << 12) | (Int(hw2 & 0x7FF) << 1)
        return offset + 4 + delta - (sign << 24)
    }
}
