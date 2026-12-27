import SwiftUI

enum ProjectInfo {
    static let repository = URL(string: "https://github.com/thalatamsainath/Doohoeek-Mini-KB-Trackpad-Firmware")!
    static let issues = repository.appending(path: "issues")
    static let support = URL(string: "https://buymeacoffee.com/thalatamsainath")!

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    static var license: String? {
        Bundle.main.url(forResource: "LICENSE", withExtension: "md")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }
}

/// Opens the About sheet.
struct AboutButton: View {
    @State private var showsAbout = false

    var body: some View {
        Button("About K31 Studio") { showsAbout = true }
            .sheet(isPresented: $showsAbout) { AboutView() }
    }
}

struct AboutView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("App Version", value: ProjectInfo.version)
                    LabeledContent("Included Firmware", value: FirmwareImage.bundledName)
                } footer: {
                    Text("Custom firmware and settings for the Doohoeek K31 folding keyboard.")
                }

                Section {
                    Link(destination: ProjectInfo.repository) {
                        Label("Source Code on GitHub", systemImage: "chevron.left.forwardslash.chevron.right")
                    }
                    Link(destination: ProjectInfo.issues) {
                        Label("Report a Problem", systemImage: "exclamationmark.bubble")
                    }
                    Link(destination: ProjectInfo.support) {
                        Label("Buy Me a Coffee", systemImage: "cup.and.saucer")
                    }
                }

                Section {
                    NavigationLink("PolyForm Noncommercial 1.0.0") { LicenseView() }
                } header: {
                    Text("License")
                } footer: {
                    Text("Copyright © 2026 Sainath Thalatam. You may use, change and share this project for noncommercial purposes.")
                }

                Section("Keyboard Firmware") {
                    Text("The included firmware contains the keyboard manufacturer’s original code. That code belongs to its owners and isn’t covered by this license.")
                    Text("Installing firmware can permanently disable your keyboard. You do this at your own risk.")
                }

                Section("Independent Project") {
                    Text("K31 Studio isn’t affiliated with or endorsed by Doohoeek, Hailuck, PixArt or Apple.")
                }

                Section("Credits") {
                    Link("fwupd", destination: URL(string: "https://github.com/fwupd/fwupd")!)
                    Link("nillkin-cube-pocket-ota", destination: URL(string: "https://github.com/hnsol/nillkin-cube-pocket-ota")!)
                }
            }
            .navigationTitle("About")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
    }
}

private struct LicenseView: View {
    @State private var text = ""

    var body: some View {
        ScrollView {
            Text(verbatim: text)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .navigationTitle("License")
        .navigationBarTitleDisplayMode(.inline)
        .task { text = ProjectInfo.license ?? "https://polyformproject.org/licenses/noncommercial/1.0.0" }
    }
}
