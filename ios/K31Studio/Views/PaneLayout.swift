import SwiftUI

/// Two panes that meet at the center of the window when it is regular width, one column otherwise.
///
/// The choice follows the size class rather than the device, so folding or unfolding an
/// iPhone Duo, rotating, and resizing a window all switch layouts live. Anything that must
/// survive the switch lives in `KeyboardModel`, not in the panes.
struct PaneLayout<Leading: View, Trailing: View, Compact: View>: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    /// Keeps content and touch targets off the fold.
    private let gutter: CGFloat = 12

    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var compact: Compact

    init(
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder trailing: () -> Trailing,
        @ViewBuilder compact: () -> Compact
    ) {
        self.leading = leading()
        self.trailing = trailing()
        self.compact = compact()
    }

    var body: some View {
        if horizontalSizeClass == .regular {
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    leading
                        .padding(.trailing, gutter)
                        .frame(width: proxy.widthBeforeCenter)
                    trailing
                        .padding(.leading, gutter)
                        .frame(maxWidth: .infinity)
                }
            }
        } else {
            compact
        }
    }
}

extension GeometryProxy {
    /// Width from this view's leading edge to the center of the window it fills.
    ///
    /// An unfolded iPhone Duo folds along that center line, while its toolbar insets only one
    /// side. Halving `size.width` would therefore put the split beside the fold, not on it.
    var widthBeforeCenter: CGFloat {
        (safeAreaInsets.leading + size.width + safeAreaInsets.trailing) / 2 - safeAreaInsets.leading
    }
}

extension View {
    /// Starts a trailing list level with the leading one, whose top margin the title removes.
    func alignedWithLeadingPane() -> some View {
        contentMargins(.top, 0, for: .scrollContent)
    }
}

/// A grouped form that splits its sections into two columns when there's room.
struct PaneForm<Leading: View, Trailing: View>: View {
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    var body: some View {
        PaneLayout {
            Form { leading }
        } trailing: {
            Form { trailing }
                .alignedWithLeadingPane()
                .pendingChangesBar()
        } compact: {
            Form {
                leading
                trailing
            }
            .pendingChangesBar()
        }
        .background(Color(.systemGroupedBackground), ignoresSafeAreaEdges: .all)
    }
}
