// Unified toolbar with playback, editing, and timeline controls

import AVFoundation
import SwiftUI

// MARK: - Timeline Controls (Unified Toolbar)

struct TimelineControls: View {
    @Binding var zoomLevel: CGFloat
    @Binding var showLogs: Bool
    @Binding var magicOptions: MagicFixOptions
    let selectedClip: VideoClip?
    var playbackState: PlaybackState
    var projectState: ProjectState
    let onSplit: () -> Void

    @Environment(AppState.self) private var appState
    @Environment(\.undoManager) private var undoManager

    @AppStorage("snapEnabled") private var snapEnabled = true
    @AppStorage("magneticTimeline") private var magneticTimeline = true
    @AppStorage("editor.videoDisplayMode") private var displayMode: VideoDisplayMode = .fit
    @AppStorage("editor.playbackSpeed") private var playbackSpeed: Double = 1.0

    // Volume state (0.0 to 1.0)
    @State private var volume: Float = 1.0
    @State private var isMuted: Bool = false

    /// One size and one rhythm for the whole bar: 2 points inside a group, 12 between groups.
    enum Metrics {
        static let button: CGFloat = 24
        static let icon: CGFloat = 12
        static let inGroup: CGFloat = 2
        static let betweenGroups: CGFloat = 12
        static let edge: CGFloat = 12
        static let height: CGFloat = 40
    }

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: Metrics.betweenGroups) {
                undoRedoSection
                timecodeSection
            }
            Spacer(minLength: Metrics.betweenGroups)
            playbackSection
            Spacer(minLength: Metrics.betweenGroups)
            HStack(spacing: Metrics.betweenGroups) {
                volumeControl
                editingSection
                timelineSection
                displayModeToggle
            }
        }
        .padding(.horizontal, Metrics.edge)
        .frame(height: Metrics.height)
        .background(SaneVideoEditorPanelBackground(emphasized: true))
        .overlay(Divider(), alignment: .bottom)
        .zIndex(100)
        .onAppear {
            if let player = playbackState.player {
                volume = player.volume
                isMuted = player.isMuted
            }
        }
    }

    // MARK: - Undo/Redo Section

    /// The window's only undo and redo buttons; they own the shortcuts too.
    private var undoRedoSection: some View {
        HStack(spacing: Metrics.inGroup) {
            BarButton(icon: "arrow.uturn.backward", tint: Theme.Colors.accent) {
                appState.performProjectCommand { undoManager?.undo() }
            }
            .keyboardShortcut("z", modifiers: [.command])
            .disabled(!appState.projectCommandsEnabled || !(undoManager?.canUndo ?? false))
            .help("Undo (⌘Z)")
            .accessibilityIdentifier("toolbar.undo")
            .accessibilityLabel("Undo")

            BarButton(icon: "arrow.uturn.forward", tint: Theme.Colors.accent) {
                appState.performProjectCommand { undoManager?.redo() }
            }
            .keyboardShortcut("z", modifiers: [.command, .shift])
            .disabled(!appState.projectCommandsEnabled || !(undoManager?.canRedo ?? false))
            .help("Redo (⌘⇧Z)")
            .accessibilityIdentifier("toolbar.redo")
            .accessibilityLabel("Redo")
        }
    }

    // MARK: - Timecode Section

    private var timecodeSection: some View {
        HStack(spacing: 4) {
            Text(timecodeString(from: playbackState.currentTime))
                .foregroundColor(.primary)
                .fontWeight(.medium)
            Text("/")
                .foregroundColor(Color.stone)
            Text(timecodeString(from: projectState.currentProject?.timeline.duration ?? .zero))
                .foregroundColor(Color.stone)
        }
        .font(.system(size: 11).monospacedDigit())
        .lineLimit(1)
        .fixedSize()
    }

    // MARK: - Playback Section

    private var playbackSection: some View {
        HStack(spacing: Metrics.inGroup) {
            BarButton(icon: "backward.frame.fill", tint: Theme.Colors.accent) { playbackState.stepBackward() }
                .help("Previous frame (←)")
                .accessibilityIdentifier("player.step_backward")
                .accessibilityLabel("Previous frame")

            BarButton(
                icon: playbackState.isPlaying ? "pause.fill" : "play.fill",
                tint: Theme.Colors.accent,
                filled: true
            ) { playbackState.togglePlayPause() }
                .padding(.horizontal, 4)
                .disabled(projectState.currentProject?.timeline.tracks.allSatisfy(\.clips.isEmpty) ?? true)
                .help("Play/Pause (Space)")
                .accessibilityIdentifier("player.toggle_play_pause")
                .accessibilityLabel(playbackState.isPlaying ? "Pause" : "Play")

            BarButton(icon: "forward.frame.fill", tint: Theme.Colors.accent) { playbackState.stepForward() }
                .help("Next frame (→)")
                .accessibilityIdentifier("player.step_forward")
                .accessibilityLabel("Next frame")

            speedControl
                .padding(.leading, 4)
        }
    }

    // MARK: - Speed Control

    private var speedControl: some View {
        Menu(
            content: {
                ForEach([0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { speed in
                    Button(
                        action: {
                            playbackSpeed = speed
                            playbackState.setPlaybackRate(Float(speed))
                        },
                        label: {
                            HStack {
                                Text("\(speed, specifier: "%g")x")
                                if playbackSpeed == speed {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    )
                }
            },
            label: {
                Text("\(playbackSpeed, specifier: "%g")x")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundColor(Color.stone)
            }
        )
        .menuStyle(.borderlessButton)
        .tint(Theme.Colors.accentSoft)
        .fixedSize()
        .help("Playback Speed")
        .accessibilityIdentifier("player.speed")
    }

    // MARK: - Volume Control

    private var volumeControl: some View {
        HStack(spacing: Metrics.inGroup) {
            BarButton(
                icon: isMuted || volume == 0 ? "speaker.slash.fill" : volumeIcon,
                tint: isMuted ? Color.stone : Theme.Colors.accent
            ) {
                isMuted.toggle()
                playbackState.player?.isMuted = isMuted
            }
            .help(isMuted ? "Unmute" : "Mute")
            .accessibilityIdentifier("player.mute")
            .accessibilityLabel(isMuted ? "Unmute audio" : "Mute audio")

            Slider(value: $volume, in: 0 ... 1) { _ in
                playbackState.player?.volume = volume
                if volume > 0, isMuted {
                    isMuted = false
                    playbackState.player?.isMuted = false
                }
            }
            .controlSize(.mini)
            .frame(width: 48)
            .tint(Theme.Colors.accent)
            .accessibilityIdentifier("player.volume")
            .accessibilityLabel("Volume")
        }
    }

    private var volumeIcon: String {
        if volume > 0.66 {
            "speaker.wave.3.fill"
        } else if volume > 0.33 {
            "speaker.wave.2.fill"
        } else if volume > 0 {
            "speaker.wave.1.fill"
        } else {
            "speaker.slash.fill"
        }
    }

    // MARK: - Editing Section

    private var editingSection: some View {
        HStack(spacing: Metrics.inGroup) {
            if let clip = selectedClip, !clip.isMissing {
                ToolButton(icon: "arrow.triangle.2.circlepath", isSelected: false, id: "player.rotate") {
                    projectState.rotateClip(clip)
                    ServiceContainer.shared.hapticsManager.impact()
                }
                .help("Rotate 90° (R)")
                .accessibilityLabel("Rotate clip 90 degrees")
            }

            ToolButton(icon: "scissors", isSelected: false, id: "SplitClipButton") {
                onSplit()
            }
            .disabled(projectState.isProcessing)
            .help("Split the clip under the playhead (⌘B)")
            .accessibilityLabel("Split clip at playhead")

            ToolButton(icon: "trash", isSelected: false, id: "DeleteClipButton") {
                if let selectedClip {
                    projectState.deleteClip(selectedClip)
                }
            }
            .disabled(selectedClip == nil || projectState.isProcessing)
            .help("Remove the clip from the timeline (⌫). Undo brings it back; the file stays.")
        }
    }

    // MARK: - Timeline Section

    private var timelineSection: some View {
        HStack(spacing: Metrics.betweenGroups) {
            HStack(spacing: Metrics.inGroup) {
                BarButton(icon: "bolt.fill", tint: snapEnabled ? Theme.Colors.accent : Color.stone.opacity(0.6)) {
                    snapEnabled.toggle()
                }
                .help("Snap (N): \(snapEnabled ? "On" : "Off")")
                .accessibilityIdentifier("timeline.toggle_snap")
                .accessibilityLabel("Snap to edges, \(snapEnabled ? "on" : "off")")

                BarButton(
                    icon: magneticTimeline ? "arrow.left.to.line.compact" : "arrow.left.to.line",
                    tint: magneticTimeline ? Theme.Colors.accent : Color.stone.opacity(0.6)
                ) { magneticTimeline.toggle() }
                    .help("Magnetic (M): \(magneticTimeline ? "On" : "Off")")
                    .accessibilityIdentifier("timeline.toggle_magnetic")
                    .accessibilityLabel("Magnetic timeline, \(magneticTimeline ? "on" : "off")")
            }

            HStack(spacing: 4) {
                Image(systemName: "minus.magnifyingglass")
                Slider(value: $zoomLevel, in: TimelineZoomCalculator.minimumZoom ... TimelineZoomCalculator.maximumZoom)
                    .controlSize(.mini)
                    .frame(width: 56)
                    .tint(Theme.Colors.accent)
                    .accessibilityIdentifier("timeline.zoom_slider")
                    .accessibilityLabel("Timeline zoom")
                Image(systemName: "plus.magnifyingglass")
            }
            .font(.system(size: Metrics.icon))
            .foregroundColor(Color.stone)
        }
    }

    // MARK: - Display Mode Toggle

    private var displayModeToggle: some View {
        BarButton(icon: displayMode.icon, tint: Theme.Colors.accent) {
            // Cycle through modes: Fit → Fill → Actual → Fit
            withAnimation(.easeInOut(duration: 0.15)) {
                switch displayMode {
                case .fit: displayMode = .fill
                case .fill: displayMode = .actual
                case .actual: displayMode = .fit
                }
            }
        }
        .help("Display: \(displayMode.label) (click to cycle)")
        .accessibilityIdentifier("player.displayMode.toggle")
        .accessibilityLabel("Display mode: \(displayMode.label)")
    }

    // MARK: - Helpers

    private func timecodeString(from time: CMTime) -> String {
        let totalSeconds = Int(time.seconds)
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        let frames = Int((time.seconds - Double(totalSeconds)) * 30)
        return String(format: "%02d:%02d:%02d:%02d", hours, minutes, seconds, frames)
    }
}

// MARK: - Bar Buttons

/// Every icon button in the timeline bar: same icon size, same hit area, same press feedback.
struct BarButton: View {
    let icon: String
    var tint: Color = .white
    var filled = false
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: TimelineControls.Metrics.icon, weight: .medium))
                .foregroundStyle(isEnabled ? tint : Color.white.opacity(0.4))
                .frame(width: TimelineControls.Metrics.button, height: TimelineControls.Metrics.button)
                .background(filled ? tint.opacity(0.18) : .clear, in: Circle())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverScale(1.1)
        .pressScale()
    }
}

struct ToolButton: View {
    let icon: String
    let isSelected: Bool
    let id: String
    let action: () -> Void

    var body: some View {
        BarButton(icon: icon, tint: isSelected ? Theme.Colors.accent : .white, action: action)
            .simultaneousGesture(
                TapGesture().onEnded {
                    ServiceContainer.shared.hapticsManager.selection()
                }
            )
            .accessibilityIdentifier(id)
    }
}
