import SwiftUI

struct ConnectView: View {
    var body: some View {
        PaneLayout {
            ScrollView { ConnectIntro().padding(24) }
                .scrollBounceBehavior(.basedOnSize)
                .defaultScrollAnchor(.center, for: .alignment)
        } trailing: {
            ScrollView { ConnectSteps().padding(24) }
                .scrollBounceBehavior(.basedOnSize)
                .defaultScrollAnchor(.center, for: .alignment)
        } compact: {
            ScrollView {
                VStack(spacing: 32) {
                    ConnectIntro()
                    ConnectSteps()
                }
                .padding(24)
            }
            .scrollBounceBehavior(.basedOnSize)
            .defaultScrollAnchor(.center, for: .alignment)
        }
        .background(Color(.systemGroupedBackground), ignoresSafeAreaEdges: .all)
    }
}

private struct ConnectIntro: View {
    @Environment(KeyboardModel.self) private var model

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: isUnsupported ? "arrow.down.circle" : "keyboard")
                .font(.system(size: 64))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            VStack(spacing: 8) {
                Text(title)
                    .font(.title.bold())
                Text(message)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            VStack(spacing: 12) {
                if isUnsupported {
                    Button {
                        model.prepareFirmwareSheet()
                    } label: {
                        Label("Install K31_MOD_11 Firmware…", systemImage: "cpu")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
                if isUnsupported {
                    connectButton.buttonStyle(.bordered)
                } else {
                    connectButton.buttonStyle(.borderedProminent)
                }
                if !isUnsupported {
                    Button {
                        model.prepareFirmwareSheet()
                    } label: {
                        Text("Firmware Update & Pre-Flight Test…")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                Button("Try Without a Keyboard") {
                    Task { await model.connect(demo: true) }
                }
                .buttonStyle(.borderless)
                AboutButton()
                    .buttonStyle(.borderless)
            }
            .controlSize(.large)
            .disabled(isConnecting || model.activity != nil)
        }
        .frame(maxWidth: 380)
        .frame(maxWidth: .infinity)
    }

    private var connectButton: some View {
        Button {
            Task { await model.connect() }
        } label: {
            HStack(spacing: 8) {
                if isConnecting { ProgressView().controlSize(.small) }
                Text(isConnecting ? "Connecting…" : (isUnsupported ? "Reconnect" : "Connect"))
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var isConnecting: Bool { model.phase == .connecting }

    private var isUnsupported: Bool {
        if case .unsupported = model.phase { true } else { false }
    }

    private var title: LocalizedStringKey {
        if case .unsupported(let rev) = model.phase, rev.hasPrefix("K31_MOD_v") {
            "Firmware Update Available"
        } else {
            isUnsupported ? "Install K31_MOD_11 Firmware" : "Connect Your K31"
        }
    }

    private var message: LocalizedStringKey {
        if case .unsupported(let revision) = model.phase {
            if revision.hasPrefix("K31_MOD_v") {
                "Your keyboard is running \(revision). Install K31_MOD_11 directly over Bluetooth to unlock Pinch-to-Zoom, the 13-zone Capacitive Touch Bar, and Live Gesture Detection."
            } else {
                "This keyboard is running \(revision.isEmpty ? "stock firmware" : revision). You can install K31_MOD_11 directly from this device while keeping stock firmware preserved in Bank 1."
            }
        } else {
            "Customize gestures, Pinch-to-Zoom, the capacitive Touch Bar, pointer speed and channels on your folding keyboard."
        }
    }
}

private struct ConnectSteps: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            step("rectangle.expand.vertical", "Unfold the keyboard", "Press a key to wake it.")
            step("dot.radiowaves.left.and.right", "Pair it with this device", "In Settings > Bluetooth, connect to WirelessKeyboard.")
            step("cpu", "Install or update K31_MOD_11", "Flash directly from iPhone, iPhone Duo or iPad with automatic Stock Bank 1 protection.")
        }
        .frame(maxWidth: 380, alignment: .leading)
        .frame(maxWidth: .infinity)
    }

    private func step(_ symbol: String, _ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
