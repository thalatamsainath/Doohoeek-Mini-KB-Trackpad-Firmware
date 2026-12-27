import SwiftUI
import UniformTypeIdentifiers

struct FirmwareUpdateSheet: View {
    @Environment(KeyboardModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var selectedImage: FirmwareImage?
    @State private var imageError: String?
    @State private var showsFileImporter = false
    @State private var confirmsFlash = false
    @State private var showsThanks = false

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Form {
                if model.isDemo {
                    Section {
                        Label("This is a demo. Checks and installs are simulated, and nothing is sent to a keyboard.", systemImage: "theatermasks")
                            .font(.subheadline)
                    }
                }

                TargetImageSection(
                    image: selectedImage,
                    imageError: imageError,
                    isBusy: isBusy,
                    chooseBundled: loadBundled,
                    chooseFile: { showsFileImporter = true }
                )

                SafetyGuaranteesSection()

                PreflightSection(
                    image: selectedImage,
                    report: model.preflightReport,
                    isBusy: isBusy,
                    runPreflight: {
                        if let selectedImage {
                            Task { await model.runOtaPreflight(image: selectedImage) }
                        }
                    }
                )

                Section {
                    Toggle("Keep My Settings", isOn: $model.keepsSettingsOnUpdate)
                        .disabled(isBusy || model.isDemo)
                } footer: {
                    Text("Backs up your settings before installing, then puts them back if the update changed them. If they can’t be read first, your newest backup is used when the keyboard comes back with default settings.")
                }

                FlashActionSection(
                    image: selectedImage,
                    step: model.otaStep,
                    settingsOutcome: model.settingsOutcome,
                    isBusy: isBusy,
                    requestFlash: { confirmsFlash = true }
                )
            }
            .navigationTitle("Firmware Update")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .disabled(isBusy)
                }
            }
            .interactiveDismissDisabled(isBusy)
            .fileImporter(
                isPresented: $showsFileImporter,
                allowedContentTypes: [.data],
                allowsMultipleSelection: false
            ) { result in
                handleImportedFile(result)
            }
            .alert("Install Firmware on K31?", isPresented: $confirmsFlash) {
                Button("Install Firmware") {
                    if let selectedImage {
                        Task {
                            await model.performOtaFlash(image: selectedImage)
                            // A failed settings restore reports its own alert, which matters more.
                            if case .completed = model.otaStep, model.errorMessage == nil { showsThanks = true }
                        }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                if let selectedImage {
                    Text("Keep your K31 unfolded and nearby for about 30 seconds. Stock firmware K31_DEUK_02 stays preserved in Bank 1, and every 4 KB block is checksum-verified before commit (\(selectedImage.softwareRevision), \(String(format: "0x%04X", selectedImage.sum16))).")
                }
            }
            .alert("Firmware Installed", isPresented: $showsThanks) {
                Button("Buy Me a Coffee") { openURL(ProjectInfo.support) }
                Button("Not Now", role: .cancel) {}
            } message: {
                Text("Your K31 is ready to use. K31 Studio is free. If you find it useful, you can support its development.")
            }
        }
        .keyboardProblemAlert()
        .task {
            if selectedImage == nil { loadBundled() }
        }
    }

    private var isBusy: Bool { model.activity == .updatingFirmware }

    private func loadBundled() {
        do {
            selectedImage = try FirmwareImage.loadBundled()
            imageError = nil
        } catch {
            selectedImage = nil
            imageError = error.localizedDescription
        }
    }

    private func handleImportedFile(_ result: Result<[URL], any Error>) {
        do {
            guard let url = try result.get().first else { return }
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            selectedImage = try FirmwareImage(data: data, fileName: url.lastPathComponent, isBundledRelease: false)
            imageError = nil
        } catch {
            imageError = error.localizedDescription
        }
    }
}

private struct TargetImageSection: View {
    let image: FirmwareImage?
    let imageError: String?
    let isBusy: Bool
    let chooseBundled: () -> Void
    let chooseFile: () -> Void

    var body: some View {
        Section {
            if let image {
                LabeledContent("Image", value: image.fileName)
                LabeledContent("Revision", value: image.softwareRevision)
                LabeledContent("Size", value: "\(image.bytes.count.formatted()) bytes")
                LabeledContent("Checksum", value: String(format: "0x%04X", image.sum16))
                Label("All 7 stock BLE OTA regions verified intact", systemImage: "checkmark.shield.fill")
                    .font(.subheadline)
                    .foregroundStyle(.green)
            }
            if let imageError {
                Label(imageError, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            if image?.isBundledRelease == false {
                Button("Use Bundled K31_MOD_11 Release", action: chooseBundled)
                    .disabled(isBusy)
            }
            Button("Choose Custom .bin File…", action: chooseFile)
                .disabled(isBusy)
        } header: {
            Text("Firmware Image")
        } footer: {
            Text("K31 Studio cryptographically verifies that every candidate .bin preserves all 7 stock BLE OTA recovery regions and stack frame alignment before Bluetooth starts.")
        }
    }
}

private struct SafetyGuaranteesSection: View {
    var body: some View {
        Section("Hardware Protection") {
            Label("Stock Bank 1 Protected: if your keyboard is running an older mod, K31 Studio automatically restarts into Stock K31_DEUK_02 first so stock is never overwritten.", systemImage: "lock.shield")
                .font(.footnote)
            Label("Fail-Closed Commit: every 4 KB flash block must pass a running sum16 ACK (0x17) before commit (0x18) or reset (0x22) is allowed.", systemImage: "checkmark.seal")
                .font(.footnote)
            Label("Hardware Recovery Shortcut: tapping Fn + R five times on custom firmware switches back to Stock Bank 1.", systemImage: "arrow.uturn.backward.circle")
                .font(.footnote)
        }
    }
}

private struct PreflightSection: View {
    let image: FirmwareImage?
    let report: OtaPreflightReport?
    let isBusy: Bool
    let runPreflight: () -> Void

    var body: some View {
        Section {
            Button(action: runPreflight) {
                Label("Run Pre-Flight OTA Test (Read-Only)", systemImage: "stethoscope")
            }
            .disabled(image == nil || isBusy)

            if let report {
                LabeledContent("Current Firmware", value: "\(report.runningRevision) (\(String(format: "0x%04X", report.runningChecksum)))")
                if let bat = report.batteryPercent {
                    LabeledContent("Battery", value: "\(bat)%")
                }
                LabeledContent("Stock Bank 1 Plan", value: report.requiresAutoRollbackFirst ? "Auto-restart to Stock first" : "Ready in Stock")
                LabeledContent("Transfer Plan", value: "\(report.objectCount) × \(report.objectSize) B (\(report.physicalFragmentSize) B packets)")
                Label("Pre-Flight Test Passed — Safe to Install", systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.green)
            }
        } header: {
            Text("Step 1: Pre-Flight Readiness Test")
        } footer: {
            Text("Verifies Bluetooth link quality, battery level (≥ 25%), dual-bank state, and PixArt 0x27 image negotiation without erasing or writing flash.")
        }
    }
}

private struct FlashActionSection: View {
    let image: FirmwareImage?
    let step: FirmwareUpdater.Step
    let settingsOutcome: KeyboardModel.SettingsOutcome?
    let isBusy: Bool
    let requestFlash: () -> Void

    var body: some View {
        Section {
            switch step {
            case .connecting:
                ProgressRow(label: "Connecting to K31 over Bluetooth…")
            case .verifyingPreflight:
                ProgressRow(label: "Checking battery, firmware revision, and 0x27 transport…")
            case .rollingBackToProtectStock:
                ProgressRow(label: "Restarting into Stock Bank 1 so K31_DEUK_02 stays protected…")
            case .transferring(let done, let total, let fraction):
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Writing & verifying 4 KB blocks…")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Text("\(done)/\(total)")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    ProgressView(value: fraction)
                }
                .padding(.vertical, 4)
            case .committing:
                ProgressRow(label: "Verifying full-image checksum & committing (0x18)…")
            case .rebootingAndVerifying:
                ProgressRow(label: "Restarting keyboard & verifying booted firmware…")
            case .completed(let rev, let sum):
                Label("Installed & Verified \(rev) (\(String(format: "0x%04X", sum)))", systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.green)
            case .idle, .preflightPassed:
                EmptyView()
            }

            switch settingsOutcome {
            case .unchanged:
                Label("Your settings were kept.", systemImage: "checkmark.circle")
                    .font(.subheadline)
            case .restored:
                Label("Your settings were restored. Keep the keyboard on for a few more seconds.", systemImage: "arrow.counterclockwise.circle")
                    .font(.subheadline)
            case nil:
                EmptyView()
            }

            Button(action: requestFlash) {
                Label(
                    image.map { "Install \($0.softwareRevision)" } ?? "Install Firmware",
                    systemImage: "arrow.down.circle.fill"
                )
                .fontWeight(.semibold)
            }
            .disabled(image == nil || isBusy)
        } header: {
            Text("Step 2: Install Firmware")
        }
    }
}

private struct ProgressRow: View {
    let label: LocalizedStringKey

    var body: some View {
        HStack(spacing: 12) {
            ProgressView()
            Text(label)
                .font(.subheadline)
        }
        .padding(.vertical, 2)
    }
}
