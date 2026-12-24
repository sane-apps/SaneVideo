import AppKit
import SwiftUI

extension View {
    /// Shows the whole sheet when the main window has room for it, and scrolls when it does not.
    /// `minHeight` is the height that fits the smallest window.
    func sheetSize(width: CGFloat, minHeight: CGFloat) -> some View {
        modifier(SheetSizeModifier(width: width, minHeight: minHeight))
    }
}

enum SheetSizePolicy {
    /// Window kept visible above and below the sheet, together.
    static let margin: CGFloat = 60

    static func height(content: CGFloat, minHeight: CGFloat, windowHeight: CGFloat) -> CGFloat {
        max(minHeight, min(content, windowHeight - margin)).rounded()
    }
}

private struct SheetSizeModifier: ViewModifier {
    let width: CGFloat
    let minHeight: CGFloat
    @State private var windowHeight = MainWindowActionStorage.shared.mainWindow?.frame.height ?? 0

    func body(content: Content) -> some View {
        SheetSizeLayout(width: width, minHeight: minHeight, windowHeight: windowHeight) { content }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResizeNotification)) { note in
                guard let window = note.object as? NSWindow,
                      window === MainWindowActionStorage.shared.mainWindow else { return }
                windowHeight = window.frame.height
            }
    }
}

/// Asks the sheet how tall it would be without scrolling. A fixed frame cannot do that.
private struct SheetSizeLayout: Layout {
    let width: CGFloat
    let minHeight: CGFloat
    let windowHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let content = subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: nil)).height ?? 0
        return CGSize(
            width: width,
            height: SheetSizePolicy.height(content: content, minHeight: minHeight, windowHeight: windowHeight)
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
