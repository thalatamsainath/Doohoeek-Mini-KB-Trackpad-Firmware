import SwiftUI

extension View {
    /// Shows the Try and Save buttons at the bottom while there is something to send or save.
    func pendingChangesBar() -> some View {
        safeAreaBar(edge: .bottom) { PendingChangesBar() }
    }
}

private struct PendingChangesBar: View {
    @Environment(KeyboardModel.self) private var model

    var body: some View {
        let hasEdits = model.hasEdits
        if hasEdits || model.needsSave {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    PendingChangesText(hasEdits: hasEdits).fixedSize()
                    Spacer(minLength: 12)
                    PendingChangesButtons(hasEdits: hasEdits)
                }
                VStack(alignment: .leading, spacing: 10) {
                    PendingChangesText(hasEdits: hasEdits)
                    HStack(spacing: 12) {
                        PendingChangesButtons(hasEdits: hasEdits)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .frame(maxWidth: 640)
            .glassEffect(.regular, in: .rect(cornerRadius: 28))
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
    }
}

private struct PendingChangesText: View {
    let hasEdits: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(hasEdits ? "Changes not sent" : "Trying changes")
                .font(.subheadline.weight(.semibold))
            Text(hasEdits ? "Try them now or save them." : "Lost when the keyboard restarts.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct PendingChangesButtons: View {
    @Environment(KeyboardModel.self) private var model
    let hasEdits: Bool

    var body: some View {
        Group {
            if hasEdits {
                Button("Undo", systemImage: "arrow.uturn.backward") { model.discardEdits() }
                    .labelStyle(.iconOnly)
                Button("Try") { Task { await model.apply() } }
            }
            Button("Save") { Task { await model.save() } }
                .buttonStyle(.borderedProminent)
        }
        .buttonStyle(.bordered)
        .disabled(model.activity != nil)
    }
}
