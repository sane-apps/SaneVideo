import SwiftUI
import UniformTypeIdentifiers

/// Library panel for managing project clips
struct LibraryView: View {
    @Environment(AppState.self) var appState
    @Binding var selectedClip: VideoClip?
    @State private var showingAudioImporter = false

    var body: some View {
        VStack(spacing: 0) {
            importHeader
            
            Divider()

            HStack {
                Text(String(localized: "sidebar.clips.header", defaultValue: "Project Clips"))
                    .font(.system(size: Theme.Typography.fontSizeXS))
                    .foregroundColor(Color.stone)
                Spacer()
                Text(clipCount == 1 ? "1 clip" : "\(clipCount) clips")
                    .font(.system(size: Theme.Typography.fontSizeXS))
                    .foregroundStyle(Theme.Colors.textPrimary.opacity(0.75))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            clipsListView
        }
    }

    private var importHeader: some View {
        // Processing progress lives in the Inspector (Magic Fix section), where the user starts operations.
        HStack(spacing: 8) {
            ImportButtonGroup()
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var clipsListView: some View {
        if let project = appState.projectState.currentProject, !project.timeline.tracks.allSatisfy({ $0.clips.isEmpty }) {
            // Same rhythm as the Projects tab: rows 6 points in, headings lined up with their text.
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(project.timeline.tracks.filter { !$0.clips.isEmpty }) { track in
                        Text(track.type.rawValue.capitalized)
                            .font(.system(size: Theme.Typography.fontSizeXS, weight: .semibold))
                            .foregroundStyle(Theme.Colors.textPrimary.opacity(0.7))
                            .padding(.horizontal, 6)
                            .padding(.top, 10)
                            .padding(.bottom, 2)
                        ForEach(track.clips) { clip in
                            LibraryClipRowWrapper(clip: clip, selectedClip: $selectedClip)
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 8)
            }
        } else {
            emptyClipsView
        }
    }

    private var emptyClipsView: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "film.stack")
                .font(.system(size: 40))
                .foregroundStyle(Theme.Colors.textPrimary.opacity(0.75))
            Text(String(localized: "sidebar.empty.title", defaultValue: "No clips yet"))
                .font(.headline)
                .foregroundColor(Color.stone)
            Text(String(localized: "sidebar.empty.message", defaultValue: "Import video or record to get started"))
                .font(.system(size: Theme.Typography.fontSizeXS))
                .foregroundColor(Color.stone)
            Spacer()
        }
        .padding()
    }

    private var clipCount: Int {
        appState.projectState.currentProject?.timeline.tracks.reduce(0) { $0 + $1.clips.count } ?? 0
    }
}

// MARK: - Helper Views

struct LibraryClipRowWrapper: View {
    let clip: VideoClip
    @Binding var selectedClip: VideoClip?
    @Environment(AppState.self) var appState
    @State private var showDeleteConfirmation = false

    var body: some View {
        HStack(spacing: 4) {
            LibraryClipRow(clip: clip, isSelected: selectedClip?.id == clip.id)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            selectedClip = clip
            appState.playbackState.seek(to: clip.startTime)
        }
        .onDrag {
            NSItemProvider(object: clip.id.uuidString as NSString)
        }
        .contextMenu {
            LibraryClipContextMenu(clip: clip) {
                showDeleteConfirmation = true
            }
        }
        .confirmationDialog(
            String(localized: "sidebar.delete.title", defaultValue: "Delete File from Disk?"),
            isPresented: $showDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button(String(localized: "sidebar.action.delete", defaultValue: "Delete") + " '\(clip.url.lastPathComponent)'", role: .destructive) {
                appState.projectState.deleteClipFile(clip)
            }
            .accessibilityIdentifier("sidebar.delete_disk_confirm")

            Button(String(localized: "sidebar.action.cancel", defaultValue: "Cancel"), role: .cancel) {}
        } message: {
            Text(String(localized: "sidebar.delete.message", defaultValue: "This will move the source file to the Trash. This action cannot be undone."))
        }
    }
}

struct LibraryClipContextMenu: View {
    let clip: VideoClip
    let onRequestDeleteFile: () -> Void
    @Environment(AppState.self) var appState

    var body: some View {
        Group {
            Button {
                Task { _ = try? await appState.projectState.generateCaptions(for: clip) }
            } label: {
                Label(String(localized: "sidebar.menu.captions", defaultValue: "Generate Captions"), systemImage: "captions.bubble")
            }
            .accessibilityIdentifier("sidebar.menu.captions")

            Button { appState.projectState.removeSilence(from: clip) } label: {
                Label(String(localized: "sidebar.menu.remove_silence", defaultValue: "Remove Silence"), systemImage: "waveform.path")
            }
            .accessibilityIdentifier("sidebar.menu.remove_silence")

            Button { appState.projectState.removeFillerWords(from: clip) } label: {
                Label(String(localized: "sidebar.menu.remove_fillers", defaultValue: "Remove Fillers"), systemImage: "text.badge.minus")
            }
            .disabled(clip.captions.isEmpty)
            .accessibilityIdentifier("sidebar.menu.remove_fillers")

            Divider()

            Button { appState.projectState.rotateClip(clip) } label: {
                Label(String(localized: "sidebar.menu.rotate", defaultValue: "Rotate 90°"), systemImage: "rotate.right")
            }
            .accessibilityIdentifier("sidebar.menu.rotate")

            Button(String(localized: "sidebar.menu.finder", defaultValue: "Show in Finder")) {
                NSWorkspace.shared.activateFileViewerSelecting([clip.url])
            }
            .accessibilityIdentifier("sidebar.menu.finder")

            Divider()

            Button(role: .destructive) {
                appState.projectState.deleteClip(clip)
            } label: {
                Label(String(localized: "sidebar.menu.remove", defaultValue: "Remove from Project"), systemImage: "xmark.bin")
            }
            .accessibilityIdentifier("sidebar.menu.remove")

            Button(role: .destructive) {
                onRequestDeleteFile()
            } label: {
                Label(String(localized: "sidebar.menu.delete_disk", defaultValue: "Delete File from Disk..."), systemImage: "trash")
            }
            .accessibilityIdentifier("sidebar.menu.delete_disk")
        }
    }
}

// MARK: - Helper Views

struct ImportButtonGroup: View {
    @Environment(AppState.self) var appState
    @State private var showingAudioImporter = false
    
    var body: some View {
        HStack(spacing: 8) {
            importVideoButton
            importAudioButton
        }
        .fileImporter(
            isPresented: $showingAudioImporter,
            allowedContentTypes: [.audio, .mp3, .wav, .aiff],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case let .success(urls):
                if let url = urls.first {
                    Task {
                        await appState.projectState.addAudioToTimeline(url: url)
                    }
                }
            case let .failure(error):
                ServiceContainer.shared.toastManager.show(
                    String(localized: "sidebar.error.import_audio", defaultValue: "Failed to import audio") + ": \(error.localizedDescription)",
                    type: .error
                )
            }
        }
    }

    private var importVideoButton: some View {
        Button(action: { appState.importVideo() }, label: {
            Label("Video", systemImage: "video.badge.plus")
        })
        .buttonStyle(.bordered)
        .tint(Theme.Colors.accent)
        .help("Import Video (Cmd+I)")
    }

    private var importAudioButton: some View {
        Button(action: { showingAudioImporter = true }, label: {
            Label("Audio", systemImage: "waveform.badge.plus")
        })
        .buttonStyle(.bordered)
        .tint(Theme.Colors.accent)
        .help("Import Audio File")
    }
}
