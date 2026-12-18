import CoreMedia
import SwiftUI

// MARK: - Video Display Modes

enum VideoDisplayMode: String, CaseIterable {
    case fit      // Fit entire video (may have letterboxing)
    case fill     // Fill container (may crop edges)
    case actual   // Actual size (1:1 pixels, scrollable if larger)

    var label: String {
        switch self {
        case .fit: return "Fit"
        case .fill: return "Fill"
        case .actual: return "Actual Size"
        }
    }

    var icon: String {
        switch self {
        case .fit: return "rectangle.arrowtriangle.2.inward"
        case .fill: return "rectangle.arrowtriangle.2.outward"
        case .actual: return "1.square"
        }
    }
}

// MARK: - Grid Pattern Shape

struct GridPattern: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let step: CGFloat = 40

        for x in stride(from: 0, through: rect.width, by: step) {
            path.move(to: CGPoint(x: x, y: 0))
            path.addLine(to: CGPoint(x: x, y: rect.height))
        }

        for y in stride(from: 0, through: rect.height, by: step) {
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: rect.width, y: y))
        }

        return path
    }
}

// MARK: - Collapse Button

struct CollapseButton: View {
    static let width: CGFloat = 16

    @Binding var isCollapsed: Bool
    let edge: HorizontalEdge

    /// A tab on the outside edge of an open panel; a plain bar button once the panel is folded.
    private var tabShape: UnevenRoundedRectangle {
        let outer: CGFloat = isCollapsed ? 0 : 6
        return edge == .leading
            ? UnevenRoundedRectangle(bottomTrailingRadius: outer, topTrailingRadius: outer)
            : UnevenRoundedRectangle(topLeadingRadius: outer, bottomLeadingRadius: outer)
    }

    var body: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                isCollapsed.toggle()
            }
        } label: {
            Image(systemName: chevronName)
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(Theme.Colors.textSecondary)
                .frame(width: Self.width, height: 44)
                .background(isCollapsed ? Color.clear : Theme.Colors.editorPanelElevated, in: tabShape)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isCollapsed ? String(localized: "action.show_panel", defaultValue: "Show Panel") : String(localized: "action.hide_panel", defaultValue: "Hide Panel"))
    }

    private var chevronName: String {
        switch edge {
        case .leading:
            return isCollapsed ? "chevron.right" : "chevron.left"
        case .trailing:
            return isCollapsed ? "chevron.left" : "chevron.right"
        }
    }
}

// MARK: - Timeline Keyboard Modifier
// Extracted to help compiler type-check the complex EditorLayoutView body

struct TimelineKeyboardModifier: ViewModifier {
    @Environment(AppState.self) var appState

    // J/K/L shuttle rate tracking (stacks: 1x → 2x → 4x)
    @State private var shuttleRate: Float = 1.0

    let onPrevBoundary: () -> Void
    let onNextBoundary: () -> Void
    let onExtendPrev: () -> Void
    let onExtendNext: () -> Void
    let onSelectAll: () -> Void
    let onDeselectAll: () -> Void
    let onSelectAtPlayhead: () -> Void

    func body(content: Content) -> some View {
        content
            .focusable()
            .focusEffectDisabled()
            // Up Arrow: Shift = extend selection, plain = previous boundary
            .onKeyPress(.upArrow, phases: .down) { press in
                if press.modifiers.contains(.shift) {
                    onExtendPrev()
                } else {
                    onPrevBoundary()
                }
                return .handled
            }
            // Down Arrow: Shift = extend selection, plain = next boundary
            .onKeyPress(.downArrow, phases: .down) { press in
                if press.modifiers.contains(.shift) {
                    onExtendNext()
                } else {
                    onNextBoundary()
                }
                return .handled
            }
            .onKeyPress(KeyEquivalent("a"), phases: .down) { press in
                if press.modifiers.contains(.command) {
                    onSelectAll()
                    return .handled
                }
                return .ignored
            }
            .onKeyPress(.escape) {
                onDeselectAll()
                return .handled
            }
            .onKeyPress(KeyEquivalent("d")) {
                onSelectAtPlayhead()
                return .handled
            }
            // J = shuttle backward (-1x → -2x → -4x).
            .onKeyPress(KeyEquivalent("j")) {
                if shuttleRate > 0 {
                    shuttleRate = -1.0
                } else {
                    shuttleRate = max(-4.0, shuttleRate * 2)
                }
                appState.playbackState.setPlaybackRate(shuttleRate)
                return .handled
            }
            .onKeyPress(KeyEquivalent("k")) {
                shuttleRate = 1.0 // Reset for next J/L press
                appState.playbackState.pause()
                return .handled
            }
            // L = shuttle forward (1x → 2x → 4x).
            .onKeyPress(KeyEquivalent("l")) {
                if shuttleRate <= 0 {
                    shuttleRate = 1.0
                } else {
                    shuttleRate = min(4.0, shuttleRate * 2)
                }
                appState.playbackState.setPlaybackRate(shuttleRate)
                return .handled
            }
    }
}

/// Which side panels are folded. Both need 1370 points beside the timeline controls; in a narrower
/// window the controls used to run off the right edge, so only one panel stays open there.
struct EditorPanels: Equatable {
    enum Panel { case sidebar, inspector }

    static let sidebarWidth: CGFloat = 290
    static let inspectorWidth: CGFloat = 320
    static let collapsedWidth: CGFloat = 20 // Room for the toggle button
    static let centerMinimumWidth: CGFloat = 760 // Timeline controls at their tightest
    static let minimumEditorWidth = collapsedWidth + centerMinimumWidth + inspectorWidth

    var sidebarCollapsed = false
    var inspectorCollapsed = false
    private(set) var foldedToFit: Panel?

    static func bothFit(width: CGFloat) -> Bool {
        width >= sidebarWidth + centerMinimumWidth + inspectorWidth
    }

    mutating func fit(width: CGFloat) {
        if Self.bothFit(width: width) {
            switch foldedToFit {
            case .sidebar: sidebarCollapsed = false
            case .inspector: inspectorCollapsed = false
            case nil: break
            }
            foldedToFit = nil
        } else if !sidebarCollapsed, !inspectorCollapsed {
            sidebarCollapsed = true
            foldedToFit = .sidebar
        }
    }

    /// Call after a panel was opened; folds the other one when both do not fit.
    mutating func opened(_ panel: Panel, width: CGFloat) {
        guard !Self.bothFit(width: width), !sidebarCollapsed, !inspectorCollapsed else { return }
        switch panel {
        case .sidebar: inspectorCollapsed = true; foldedToFit = .inspector
        case .inspector: sidebarCollapsed = true; foldedToFit = .sidebar
        }
    }
}

// MARK: - Preview Captions

extension VideoProject {
    /// The caption to show over the preview, and its time in the source media.
    /// Reads the clip from the project by id: the editor's selected clip is a copy, and it goes
    /// stale when captions are added or words are cut.
    func previewCaption(at time: CMTime, preferring selectedClipId: UUID?) -> (Caption, CMTime)? {
        let clips = timeline.tracks.flatMap(\.clips).filter {
            time >= $0.startTime && time < CMTimeAdd($0.startTime, $0.effectiveDuration)
        }
        let ordered = clips.filter { $0.id == selectedClipId } + clips.filter { $0.id != selectedClipId }
        for clip in ordered {
            // Accounts for trimStart and removedRanges.
            let mediaTime = clip.originalTime(forEffectiveTime: CMTimeSubtract(time, clip.startTime))
            if let caption = clip.captions.first(where: { mediaTime >= $0.startTime && mediaTime < $0.endTime })?
                .removingWords(in: clip.removedRanges) {
                return (caption, mediaTime)
            }
        }
        return nil
    }
}
