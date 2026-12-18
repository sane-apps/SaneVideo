import AppKit
import AVFoundation
import CoreMedia
import SwiftUI

struct EditorLayoutView: View {
    @Environment(AppState.self) var appState
    @Binding var selectedClip: VideoClip?
    @Binding var selectedClipIds: Set<UUID>

    @State private var panels = EditorPanels()
    @State private var editorWidth: CGFloat = MainWindowLayoutPolicy.editorSize.width
    @State private var lastLoadedProjectId: UUID? // For playhead restoration
    @State private var arrowKeyMonitor: Any?

    @AppStorage("editor.videoDisplayMode") private var videoDisplayMode: VideoDisplayMode = .fit

    // Kept so each new run cancels the previous one; rapid hotkey presses otherwise pile up tasks.
    @State private var magicFixTask: Task<Void, Never>?
    @State private var captionTask: Task<Void, Never>?
    @State private var audioCleanTask: Task<Void, Never>?


    var body: some View {
        VStack(spacing: 0) {
            Divider()

            // HStack with explicit widths instead of HSplitView, which handles collapsing panels poorly.
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    sidebarPane
                        .frame(width: panels.sidebarCollapsed ? EditorPanels.collapsedWidth : EditorPanels.sidebarWidth)

                    centerPane
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    inspectorPane
                        .frame(width: panels.inspectorCollapsed ? EditorPanels.collapsedWidth : EditorPanels.inspectorWidth)
                }
                .onChange(of: proxy.size.width, initial: true) { _, width in
                    editorWidth = width
                    panels.fit(width: width)
                }
            }
            .animation(.easeInOut(duration: 0.25), value: panels)
            .onChange(of: panels.sidebarCollapsed) { _, collapsed in
                if !collapsed { panels.opened(.sidebar, width: editorWidth) }
            }
            .onChange(of: panels.inspectorCollapsed) { _, collapsed in
                if !collapsed { panels.opened(.inspector, width: editorWidth) }
            }
        }

        // MARK: - Timeline Navigation Keyboard Shortcuts

        .modifier(TimelineKeyboardModifier(
            onPrevBoundary: goToPreviousClipBoundary,
            onNextBoundary: goToNextClipBoundary,
            onExtendPrev: extendSelectionToPreviousClip,
            onExtendNext: extendSelectionToNextClip,
            onSelectAll: selectAllClips,
            onDeselectAll: deselectAllClips,
            onSelectAtPlayhead: selectClipAtPlayhead
        ))
        .onAppear {
            installArrowKeys()
            if let project = appState.projectState.currentProject, lastLoadedProjectId != project.id {
                lastLoadedProjectId = project.id
                if project.currentTime > 0 {
                    appState.playbackState.seek(to: CMTime(seconds: project.currentTime, preferredTimescale: 600))
                    AppLogger.general.info("Restored playhead to \(project.currentTime)")
                }
            }
        }
        .onDisappear { removeArrowKeys() }
        .onChange(of: appState.projectState.currentProject) { _, new in
            if let newProfile = new, newProfile.id != lastLoadedProjectId {
                lastLoadedProjectId = newProfile.id
                // Clear selection immediately - old clip doesn't exist in new project
                // StateChangePipeline will auto-select first clip after debounce
                selectedClip = nil
                selectedClipIds.removeAll()
                appState.selectedClipIds.removeAll()
                if newProfile.currentTime > 0 {
                    appState.playbackState.seek(to: CMTime(seconds: newProfile.currentTime, preferredTimescale: 600))
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("TriggerMagicFix"))) { _ in
            withAnimation {
                panels.inspectorCollapsed = false
            }
            if let clip = selectedClip {
                magicFixTask?.cancel()
                magicFixTask = Task {
                    await appState.projectState.performMagicFix(for: clip, options: appState.projectState.magicFixOptions)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("TriggerMagicFixAll"))) { _ in
            magicFixTask?.cancel()
            magicFixTask = Task {
                _ = await appState.projectState.performMagicFixAll(options: appState.projectState.magicFixOptions)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("GenerateAllCaptions"))) { _ in
            captionTask?.cancel()
            captionTask = Task {
                _ = await appState.projectState.generateCaptionsAll()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("CleanAllAudio"))) { _ in
            audioCleanTask?.cancel()
            audioCleanTask = Task {
                await appState.projectState.cleanProjectAudio()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("ToggleSidebar"))) { _ in
            withAnimation { panels.sidebarCollapsed.toggle() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("ToggleInspector"))) { _ in
            withAnimation { panels.inspectorCollapsed.toggle() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("ShowSidebarProjects"))) { _ in
            // Expand sidebar if collapsed, then SidebarView will select Projects tab
            if panels.sidebarCollapsed {
                withAnimation { panels.sidebarCollapsed = false }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("ShowSidebarTranscript"))) { _ in
            // Expand sidebar if collapsed, then SidebarView will select Transcript tab
            if panels.sidebarCollapsed {
                withAnimation { panels.sidebarCollapsed = false }
            }
        }
        .background(SaneVideoEditorChromeBackground())
        .liquidGlass(radius: 0)

        // MARK: - Keyboard Shortcuts (J/K/L/Space)

        .overlay {
            // Hidden buttons for keyboard shortcuts
            Group {
                Button("") {
                    appState.playbackState.togglePlayPause()
                }
                .keyboardShortcut(.space, modifiers: [])
                .accessibilityIdentifier("shortcut.play_pause")

                Button("") {
                    appState.playbackState.pause()
                }
                .keyboardShortcut("k", modifiers: [])
                .accessibilityIdentifier("shortcut.pause")

                Button("") {
                    handleJKey()
                }
                .keyboardShortcut("j", modifiers: [])
                .accessibilityIdentifier("shortcut.shuttle_backward")

                Button("") {
                    handleLKey()
                }
                .keyboardShortcut("l", modifiers: [])
                .accessibilityIdentifier("shortcut.shuttle_forward")




                Button("") {
                    if let clip = selectedClip {
                        appState.projectState.deleteClip(clip)
                        selectedClip = nil
                    }
                }
                .keyboardShortcut(.delete, modifiers: [])
                .accessibilityIdentifier("shortcut.delete_clip")

                Button("") {
                    selectedClip = nil
                    selectedClipIds.removeAll()
                }
                .keyboardShortcut(.escape, modifiers: [])
                .accessibilityIdentifier("shortcut.deselect_all")

                Button("") {
                    selectAllClips()
                }
                .keyboardShortcut("a", modifiers: [.command])
                .accessibilityIdentifier("shortcut.select_all")

                Button("") {
                    appState.playbackState.seek(to: .zero)
                }
                .keyboardShortcut(.home, modifiers: [])
                .accessibilityIdentifier("shortcut.go_to_start")

                Button("") {
                    appState.playbackState.seek(to: appState.playbackState.duration)
                }
                .keyboardShortcut(.end, modifiers: [])
                .accessibilityIdentifier("shortcut.go_to_end")

                Button("") {
                    appState.playbackState.inPoint = appState.playbackState.currentTime
                }
                .keyboardShortcut("i", modifiers: [])
                .accessibilityIdentifier("shortcut.set_in_point")

                Button("") {
                    appState.playbackState.outPoint = appState.playbackState.currentTime
                }
                .keyboardShortcut("o", modifiers: [])
                .accessibilityIdentifier("shortcut.set_out_point")

                Button("") {
                    appState.playbackState.clearInOutPoints()
                }
                .keyboardShortcut("x", modifiers: [.command, .shift])
                .accessibilityIdentifier("shortcut.clear_in_out")

                // Up/Down arrow and D shortcuts live in menu commands: hidden buttons for them crashed
                // with a use-after-free in ButtonAction.callAsFunction.

                Button("") {
                    NotificationCenter.default.post(name: NSNotification.Name("FitTimelineToWindow"), object: nil)
                }
                .keyboardShortcut("z", modifiers: [.shift])
                .accessibilityIdentifier("shortcut.fit_to_window")

                Button("") {
                    copySelectedClip()
                }
                .keyboardShortcut("c", modifiers: [.command])
                .accessibilityIdentifier("shortcut.copy_clip")

                Button("") {
                    cutSelectedClip()
                }
                .keyboardShortcut("x", modifiers: [.command])
                .accessibilityIdentifier("shortcut.cut_clip")

                Button("") {
                    pasteClip()
                }
                .keyboardShortcut("v", modifiers: [.command])
                .accessibilityIdentifier("shortcut.paste_clip")

                Button("") {
                    duplicateSelectedClip()
                }
                .keyboardShortcut("d", modifiers: [.command])
                .accessibilityIdentifier("shortcut.duplicate_clip")

                Button("") {
                    applyMagicFix()
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .accessibilityIdentifier("shortcut.magic_fix")
            }
            .disabled(!appState.projectCommandsEnabled)
            .opacity(0)
            .allowsHitTesting(false)
        }
    }

    // MARK: - Layout Panes

    private var sidebarPane: some View {
        ZStack(alignment: .trailing) {
            if !panels.sidebarCollapsed {
                SidebarView(selectedClip: $selectedClip)
                    .frame(width: EditorPanels.sidebarWidth, alignment: .leading)
                    .clipped()
                    .transition(.opacity)
            }

            CollapseButton(isCollapsed: $panels.sidebarCollapsed, edge: .leading)
                .accessibilityIdentifier(AccessibilityIdentifiers.sidebarToggle)
                .offset(x: 8)
                .zIndex(1)
        }
        .background(SaneVideoEditorPanelBackground())
    }

    private var centerPane: some View {
        VStack(spacing: 0) {
            GeometryReader { geometry in
                ZStack {
                    SaneVideoEditorChromeBackground()

                    // Show thumbnail until player is ready, then show AVPlayer
                    if let player = appState.playbackState.player {
                        EditorVideoPlayerView(
                            player: player,
                            availableSize: geometry.size,
                            displayMode: videoDisplayMode,
                            selectedClip: selectedClip,
                            projectState: appState.projectState,
                            captionData: currentCaption(for: selectedClip, at: appState.playbackState.currentTime),
                            project: appState.projectState.currentProject
                        )
                    } else if let project = appState.projectState.currentProject,
                              project.timeline.tracks.contains(where: { !$0.clips.isEmpty }) {
                        // This makes project switching instant - no composition until play
                        EditorThumbnailPreviewView(
                            project: project,
                            availableSize: geometry.size,
                            selectedClip: selectedClip,
                            currentTime: appState.playbackState.currentTime,
                            onPlay: { appState.playbackState.play() },
                            isPlayerReady: appState.playbackState.player != nil,
                            isPreparingPreview: appState.playbackState.isPreparingComposition,
                            captionData: currentCaption(for: selectedClip, at: appState.playbackState.currentTime)
                        )
                    } else {
                        EditorEmptyStateView(
                            onImport: { appState.importVideo() },
                            onRecord: {
                                withAnimation(.smoothUI) {
                                    appState.appMode = .recording
                                }
                            }
                        )
                    }
                }
            }

            SaneTimelineView(
                selectedClip: $selectedClip,
                selectedClipIds: $selectedClipIds
            )
            .frame(height: 240) // Fits the toolbar (42pt), ruler (40pt) and tracks.
        }
    }

    private var inspectorPane: some View {
        ZStack(alignment: .leading) {
            CollapseButton(isCollapsed: $panels.inspectorCollapsed, edge: .trailing)
                .accessibilityIdentifier(AccessibilityIdentifiers.inspectorToggle)
                .offset(x: -8)
                .zIndex(1)

            if !panels.inspectorCollapsed {
                StylesInspectorView(selectedClip: $selectedClip)
                    // Force re-render when selectedClip changes
                    .id(selectedClip?.id)
                    .transition(.opacity)
            }
        }
        .background(SaneVideoEditorPanelBackground(emphasized: true))
    }

    // MARK: - Arrow Keys

    /// Left/Right move the playhead one frame (Shift: 10 s) wherever focus is, except while typing.
    /// Hidden-button shortcuts fired the Shift action for a plain arrow, and onKeyPress needs focus.
    private func installArrowKeys() {
        guard arrowKeyMonitor == nil else { return }
        let playback = appState.playbackState
        // Only the editor's own window: sheets and Settings are separate windows that need their arrows.
        let editorWindow = NSApp.mainWindow ?? NSApp.keyWindow
        arrowKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak editorWindow] event in
            guard event.keyCode == 123 || event.keyCode == 124,
                  event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
                  let window = event.window, window === editorWindow,
                  window.attachedSheet == nil,
                  !(event.window?.firstResponder is NSText) else { return event }
            let forward = event.keyCode == 124
            let tenSeconds = event.modifierFlags.contains(.shift)
            MainActor.assumeIsolated {
                switch (forward, tenSeconds) {
                case (true, true): playback.seekForward10Seconds()
                case (true, false): playback.stepForward()
                case (false, true): playback.seekBackward10Seconds()
                case (false, false): playback.stepBackward()
                }
            }
            return nil
        }
    }

    private func removeArrowKeys() {
        if let arrowKeyMonitor { NSEvent.removeMonitor(arrowKeyMonitor) }
        arrowKeyMonitor = nil
    }

    // MARK: - Selection Helpers

    private func selectAllClips() {
        guard let project = appState.projectState.currentProject else { return }
        let allClips = project.timeline.tracks.flatMap(\.clips)
        selectedClipIds = Set(allClips.map(\.id))
        if selectedClip == nil, let first = allClips.first {
            selectedClip = first
        }
    }

    private func selectClipAtPlayhead() {
        guard let project = appState.projectState.currentProject else { return }
        let currentTime = appState.playbackState.currentTime

        for track in project.timeline.tracks {
            for clip in track.clips {
                let clipEnd = CMTimeAdd(clip.startTime, clip.effectiveDuration)
                if currentTime >= clip.startTime, currentTime < clipEnd {
                    selectedClip = clip
                    selectedClipIds = [clip.id]
                    return
                }
            }
        }
    }

    /// Deselect all clips (Escape key)
    private func deselectAllClips() {
        selectedClip = nil
        selectedClipIds.removeAll()
    }

    /// Extend selection to include the previous clip (Shift+Up)
    private func extendSelectionToPreviousClip() {
        guard let project = appState.projectState.currentProject else { return }

        let allClips = project.timeline.tracks
            .flatMap(\.clips)
            .sorted { $0.startTime < $1.startTime }

        guard !allClips.isEmpty else { return }

        let selectedClips = allClips.filter { selectedClipIds.contains($0.id) }
        guard let earliestSelected = selectedClips.min(by: { $0.startTime < $1.startTime }) else {
            if let first = allClips.first {
                selectedClip = first
                selectedClipIds = [first.id]
            }
            return
        }

        if let earliestIndex = allClips.firstIndex(where: { $0.id == earliestSelected.id }),
           earliestIndex > 0 {
            let previousClip = allClips[earliestIndex - 1]
            selectedClipIds.insert(previousClip.id)
            selectedClip = previousClip
            appState.playbackState.seek(to: previousClip.startTime)
        }
    }

    /// Extend selection to include the next clip (Shift+Down)
    private func extendSelectionToNextClip() {
        guard let project = appState.projectState.currentProject else { return }

        let allClips = project.timeline.tracks
            .flatMap(\.clips)
            .sorted { $0.startTime < $1.startTime }

        guard !allClips.isEmpty else { return }

        let selectedClips = allClips.filter { selectedClipIds.contains($0.id) }
        guard let latestSelected = selectedClips.max(by: { $0.startTime < $1.startTime }) else {
            if let first = allClips.first {
                selectedClip = first
                selectedClipIds = [first.id]
            }
            return
        }

        if let latestIndex = allClips.firstIndex(where: { $0.id == latestSelected.id }),
           latestIndex < allClips.count - 1 {
            let nextClip = allClips[latestIndex + 1]
            selectedClipIds.insert(nextClip.id)
            selectedClip = nextClip
            let clipEnd = CMTimeAdd(nextClip.startTime, nextClip.effectiveDuration)
            appState.playbackState.seek(to: clipEnd)
        }
    }

    // MARK: - Clip Boundary Navigation

    /// Navigate to the previous clip boundary (start or end of any clip)
    private func goToPreviousClipBoundary() {
        guard let project = appState.projectState.currentProject else { return }
        let currentTime = appState.playbackState.currentTime

        var boundaries: [CMTime] = [.zero]
        for track in project.timeline.tracks {
            for clip in track.clips {
                boundaries.append(clip.startTime)
                boundaries.append(CMTimeAdd(clip.startTime, clip.effectiveDuration))
            }
        }

        boundaries.sort { $0 < $1 }
        let tolerance = CMTime(seconds: 0.01, preferredTimescale: 600) // Small tolerance to avoid getting stuck

        if let prevBoundary = boundaries.last(where: { $0 < CMTimeSubtract(currentTime, tolerance) }) {
            appState.playbackState.seek(to: prevBoundary)
        }
    }

    /// Navigate to the next clip boundary (start or end of any clip)
    private func goToNextClipBoundary() {
        guard let project = appState.projectState.currentProject else { return }
        let currentTime = appState.playbackState.currentTime
        let duration = appState.playbackState.duration

        var boundaries: [CMTime] = [duration]
        for track in project.timeline.tracks {
            for clip in track.clips {
                boundaries.append(clip.startTime)
                boundaries.append(CMTimeAdd(clip.startTime, clip.effectiveDuration))
            }
        }

        boundaries.sort { $0 < $1 }
        let tolerance = CMTime(seconds: 0.01, preferredTimescale: 600)

        if let nextBoundary = boundaries.first(where: { $0 > CMTimeAdd(currentTime, tolerance) }) {
            appState.playbackState.seek(to: nextBoundary)
        }
    }

    // MARK: - Clipboard Operations

    @State private var clipboardClip: VideoClip?

    private func copySelectedClip() {
        guard let clip = selectedClip else { return }
        clipboardClip = clip
        ServiceContainer.shared.toastManager.show("Copied: \(clip.url.lastPathComponent)", type: .success)
    }

    private func cutSelectedClip() {
        guard let clip = selectedClip else { return }
        clipboardClip = clip
        appState.projectState.deleteClip(clip)
        selectedClip = nil
        selectedClipIds.removeAll()
        ServiceContainer.shared.toastManager.show("Cut: \(clip.url.lastPathComponent)", type: .success)
    }

    /// Paste clip from clipboard at current playhead position
    private func pasteClip() {
        guard let clip = clipboardClip else {
            ServiceContainer.shared.toastManager.show("Nothing to paste", type: .error)
            return
        }

        let currentTime = appState.playbackState.currentTime
        appState.projectState.duplicateClip(clip, atTime: currentTime)
        ServiceContainer.shared.toastManager.show("Pasted: \(clip.url.lastPathComponent)", type: .success)
    }

    /// Duplicate the selected clip immediately after it
    private func duplicateSelectedClip() {
        guard let clip = selectedClip else { return }
        let insertTime = CMTimeAdd(clip.startTime, clip.effectiveDuration)
        appState.projectState.duplicateClip(clip, atTime: insertTime)
        ServiceContainer.shared.toastManager.show("Duplicated: \(clip.url.lastPathComponent)", type: .success)
    }

    /// Apply Magic Fix to the selected clip (Cmd+Shift+M)
    private func applyMagicFix() {
        guard let clip = selectedClip else {
            ServiceContainer.shared.toastManager.show("Select a clip first", type: .error)
            return
        }

        guard !clip.isMissing else {
            ServiceContainer.shared.toastManager.show("Can't clean up: the clip's file is missing", type: .error)
            return
        }

        withAnimation {
            panels.inspectorCollapsed = false
        }

        Task {
            await appState.projectState.performMagicFix(for: clip, options: appState.projectState.magicFixOptions)
        }
    }

    // MARK: - Shuttle Playback Control

    /// J key: Play backward or decrease playback rate
    private func handleJKey() {
        let currentRate = appState.playbackState.player?.rate ?? 0
        if currentRate > 0 {
            // Playing forward, slow down or reverse
            if currentRate > 1 {
                appState.playbackState.setPlaybackRate(currentRate / 2)
            } else {
                appState.playbackState.setPlaybackRate(-1.0)
            }
        } else if currentRate == 0 {
            // Paused, start reverse playback
            appState.playbackState.setPlaybackRate(-1.0)
        } else {
            // Already playing backward, speed up reverse
            appState.playbackState.setPlaybackRate(currentRate * 2)
        }
    }

    /// L key: Play forward or increase playback rate
    private func handleLKey() {
        let currentRate = appState.playbackState.player?.rate ?? 0
        if currentRate < 0 {
            // Playing backward, slow down or forward
            if currentRate < -1 {
                appState.playbackState.setPlaybackRate(currentRate / 2)
            } else {
                appState.playbackState.setPlaybackRate(1.0)
            }
        } else if currentRate == 0 {
            // Paused, start forward playback
            appState.playbackState.play()
        } else {
            // Already playing forward, speed up
            let newRate = min(currentRate * 2, 8.0)
            appState.playbackState.setPlaybackRate(Float(newRate))
        }
    }

    // MARK: - Caption Helper

    /// Returns the caption and the corresponding media time that should be displayed at the given time for the selected clip
    private func currentCaption(for clip: VideoClip?, at time: CMTime) -> (Caption, CMTime)? {
        guard let clip else {
            // No clip selected - check all clips in timeline
            guard let project = appState.projectState.currentProject else { return nil }
            for track in project.timeline.tracks {
                for trackClip in track.clips {
                    let clipEnd = CMTimeAdd(trackClip.startTime, trackClip.effectiveDuration)
                    if time >= trackClip.startTime, time < clipEnd {
                        // Use the mapping helper to account for trimStart and removedRanges
                        let timelineOffset = CMTimeSubtract(time, trackClip.startTime)
                        let mediaTime = trackClip.originalTime(forEffectiveTime: timelineOffset)

                        if let caption = trackClip.captions.first(where: { caption in
                            mediaTime >= caption.startTime && mediaTime < caption.endTime
                        })?.removingWords(in: trackClip.removedRanges) {
                            return (caption, mediaTime)
                        }
                    }
                }
            }
            return nil
        }

        let timelineOffset = CMTimeSubtract(time, clip.startTime)
        let mediaTime = clip.originalTime(forEffectiveTime: timelineOffset)

        if let caption = clip.captions.first(where: { caption in
            mediaTime >= caption.startTime && mediaTime < caption.endTime
        })?.removingWords(in: clip.removedRanges) {
            return (caption, mediaTime)
        }
        return nil
    }

}
