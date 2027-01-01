// Timeline fit zoom, split, removed-range time mapping, magnetic snapping and the
// segments the renderer builds around a removed range.

import CoreMedia
import Foundation
@testable import SaneVideo
import Testing

@Suite("Timeline Regression Tests")
struct TimelineRegressionTests {
    private let videoURL = URL(fileURLWithPath: "/tmp/test.mp4")

    private func time(_ seconds: Double) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: 600)
    }

    @Test("Fit zoom for a 7:47 recording fits the visible width")
    func fitZoomUsesVisibleWidthForLongRecordings() {
        let duration = Double(7 * 60 + 47)
        let zoom = TimelineZoomCalculator.fitZoom(duration: duration, visibleWidth: 936)
        let renderedWidth = CGFloat(duration) * AppConstants.pixelsPerSecond * zoom

        #expect(renderedWidth <= 912.5)
        #expect(zoom > TimelineZoomCalculator.minimumZoom)
    }

    @Test("A short recording fills most of the timeline instead of a fixed minute")
    func fitZoomFillsWidthForShortClips() {
        let width: CGFloat = 900
        let zoom = TimelineZoomCalculator.fitZoom(duration: 15, visibleWidth: width)
        let renderedWidth = 15 * AppConstants.pixelsPerSecond * zoom
        #expect(renderedWidth > width * 0.8)
        #expect(renderedWidth <= width)
    }

    @Test("Fit zoom for a 10-minute recording can go below the old 0.1 clamp")
    func fitZoomCanGoBelowOldClamp() {
        let zoom = TimelineZoomCalculator.fitZoom(duration: 10 * 60, visibleWidth: 900)

        #expect(zoom < 0.1)
        #expect(zoom >= TimelineZoomCalculator.minimumZoom)
    }

    @Test("Splitting a trimmed clip divides its source range at the playhead")
    @MainActor
    func splitClipDividesSourceRange() throws {
        // 10 s of media, trimmed to start 2 s in; split 3 s into the clip.
        let clip = VideoClip(url: videoURL, duration: time(10), startTime: .zero, trimStart: time(2))
        let state = ProjectState()
        state.startNewProject()
        var project = try #require(state.currentProject)
        project.timeline.tracks = [Track(name: "Video", type: .video, clips: [clip], zIndex: 0)]
        state.currentProject = project

        state.splitClip(clip, atTimelineTime: time(3))

        let clips = try #require(state.currentProject?.timeline.tracks.first?.clips)
        #expect(clips.count == 2)
        let left = try #require(clips.first)
        let right = try #require(clips.last)
        #expect(left.id == clip.id)
        #expect(right.id != clip.id)
        #expect(left.trimStart.seconds == 2.0)
        #expect(left.trimEnd.seconds == 5.0)
        #expect(right.trimStart.seconds == 5.0, "Right part should start 5 s into the file")
        #expect(right.trimEnd.seconds == 10.0)
    }

    @Test("After Clean Up cuts 1-3 s, splitting at 2 s on the timeline cuts the file at 4 s")
    @MainActor
    func splitAfterCleanUpMapsThroughCuts() throws {
        var clip = VideoClip(url: videoURL, duration: time(10), startTime: .zero)
        clip.addRemovedRange(CMTimeRange(start: time(1), duration: time(2)))
        let state = ProjectState()
        state.startNewProject()
        var project = try #require(state.currentProject)
        project.timeline.tracks = [Track(name: "Video", type: .video, clips: [clip], zIndex: 0)]
        state.currentProject = project

        state.splitClip(clip, atTimelineTime: time(2))

        let clips = try #require(state.currentProject?.timeline.tracks.first?.clips)
        #expect(clips.count == 2)
        #expect(clips.first?.trimEnd.seconds == 4.0)
        #expect(clips.last?.trimStart.seconds == 4.0)
        #expect(clips.last?.startTime.seconds == 2.0)
    }

    @Test("A caption crossing the trim end keeps its visible part in the timeline captions (.srt)")
    func captionCrossingTrimIsClamped() {
        var clip = VideoClip(url: videoURL, duration: time(10), startTime: .zero)
        clip.trimEnd = time(5)
        clip.captions = [Caption(text: "across the cut", startTime: time(4), endTime: time(6))]
        var project = VideoProject(name: "T")
        project.timeline.tracks = [Track(name: "Video", type: .video, clips: [clip], zIndex: 0)]

        let caption = project.timelineCaptions.first
        #expect(caption?.startTime.seconds == 4.0)
        #expect((caption?.endTime.seconds ?? 0) <= 5.0)
        #expect((caption?.endTime.seconds ?? 0) > 4.9)
    }

    @Test("A caption that starts inside a Clean Up cut starts where the cut ends")
    func captionStartingInCutIsKept() {
        var clip = VideoClip(url: videoURL, duration: time(10), startTime: .zero)
        clip.addRemovedRange(CMTimeRange(start: time(1), duration: time(2)))
        clip.captions = [Caption(text: "hello there", startTime: time(2), endTime: time(5))]
        var project = VideoProject(name: "T")
        project.timeline.tracks = [Track(name: "Video", type: .video, clips: [clip], zIndex: 0)]

        let caption = project.timelineCaptions.first
        #expect(caption?.startTime.seconds == 1.0)
        #expect(abs((caption?.endTime.seconds ?? 0) - 2.98) < 0.01)
    }

    @Test("Removing 2-4 s shortens the clip and shifts later effective times")
    func captionTimeMappingWithRemovals() {
        var clip = VideoClip(url: videoURL, duration: time(10))
        clip.addRemovedRange(CMTimeRange(start: time(2), duration: time(2)))

        #expect(clip.effectiveDuration.seconds == 8.0)
        #expect(clip.originalTime(forEffectiveTime: time(1)).seconds == 1.0)
        #expect(clip.originalTime(forEffectiveTime: time(3)).seconds == 5.0)
    }

    @Test("A gap closes only when the magnetic timeline is on", arguments: [true, false])
    @MainActor
    func magneticTimelineClosesGap(enabled: Bool) {
        let clip1 = VideoClip(url: videoURL, duration: time(5), startTime: .zero)
        let clip2 = VideoClip(url: videoURL, duration: time(5), startTime: time(10))
        var timeline = Timeline(tracks: [
            Track(name: "Test Track", type: .video, clips: [clip1, clip2], zIndex: 0)
        ])

        ProjectState(magneticTimelineEnabled: { enabled }).recalculateStartTimes(in: &timeline)

        #expect(timeline.tracks[0].clips[1].startTime.seconds == (enabled ? 5.0 : 10.0))
    }

    @Test("A Clean Up cut moves the next clip up so no gap is left")
    @MainActor
    func cleanUpCutClosesGap() {
        var clip1 = VideoClip(url: videoURL, duration: time(10), startTime: .zero)
        let clip2 = VideoClip(url: videoURL, duration: time(5), startTime: time(10))
        clip1.addRemovedRange(CMTimeRange(start: time(2), duration: time(3)))
        var timeline = Timeline(tracks: [
            Track(name: "Test Track", type: .video, clips: [clip1, clip2], zIndex: 0)
        ])

        ProjectState(magneticTimelineEnabled: { true }).recalculateStartTimes(in: &timeline)

        #expect(timeline.tracks[0].clips[1].startTime.seconds == 7.0)
    }

    @Test("Deleting one split piece keeps the recording the other piece still uses")
    @MainActor
    func deleteSplitPieceKeepsSharedFile() throws {
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("shared-\(UUID().uuidString).mov")
        try Data("take".utf8).write(to: fileURL)
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let first = VideoClip(url: fileURL, duration: time(5), startTime: .zero)
        let second = VideoClip(url: fileURL, duration: time(5), startTime: time(5))
        let state = ProjectState()
        state.startNewProject()
        var project = try #require(state.currentProject)
        project.timeline.tracks = [Track(name: "Video", type: .video, clips: [first, second], zIndex: 0)]
        state.currentProject = project

        state.deleteClipFile(first)

        let clips = try #require(state.currentProject?.timeline.tracks.first?.clips)
        #expect(clips.map(\.id) == [second.id])
        #expect(clips.first?.isMissing == false)
        #expect(FileManager.default.fileExists(atPath: fileURL.path))
    }

    @Test("A removed 5-6 s range yields two render segments around it")
    func removedRangeSplitsRenderSegments() {
        var clip = VideoClip(url: videoURL, duration: time(10))
        clip.useSmoothCutForRemovals = true
        clip.addRemovedRange(CMTimeRange(start: time(5), duration: time(1)))

        let segments = VideoTrackBuilder.computeValidSegments(clip: clip, sourceDuration: clip.duration)

        #expect(segments.count == 2)
        #expect(segments.first?.duration.seconds == 5.0)
        #expect(segments.last?.start.seconds == 6.0)
        #expect(segments.last?.duration.seconds == 4.0)
    }

    @Test("Deleting a transcript line leaves later captions on their source times")
    @MainActor
    func removeRangeKeepsLaterCaptionTimes() throws {
        var clip = VideoClip(url: videoURL, duration: time(12), startTime: .zero)
        clip.captions = [
            Caption(text: "one", startTime: time(0), endTime: time(3)),
            Caption(text: "two", startTime: time(3), endTime: time(6)),
            Caption(text: "three", startTime: time(6), endTime: time(9))
        ]
        let state = ProjectState()
        state.startNewProject()
        var project = try #require(state.currentProject)
        project.timeline.tracks = [Track(name: "Video", type: .video, clips: [clip], zIndex: 0)]
        state.currentProject = project

        state.removeRange(CMTimeRange(start: time(3), end: time(6)), from: clip)

        let edited = try #require(state.currentProject?.timeline.tracks.first?.clips.first)
        #expect(edited.captions.map(\.text) == ["one", "three"])
        #expect(edited.captions.last?.startTime.seconds == 6.0, "The cut is skipped at playback, not by moving captions")
    }

    @Test("Clicking a transcript line lands on it, and the preview shows it, after a trim, a cut and any speed",
          arguments: [0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 4])
    func captionClickLandsOnItsLine(speed: Double) throws {
        // Starts at 3 s on the timeline, trimmed to 1 s, 2-4 s cut: source 6 s plays 3 s into the kept footage.
        var clip = VideoClip(url: videoURL, duration: time(10), startTime: time(3), trimStart: time(1))
        clip.addRemovedRange(CMTimeRange(start: time(2), duration: time(2)))
        clip.speed = speed
        let start = CMTime(value: 6007, timescale: 1000)
        let line = Caption(text: "later", startTime: start, endTime: time(7))
        clip.captions = [Caption(text: "earlier", startTime: time(4.5), endTime: start), line]
        var project = VideoProject(name: "Talk")
        project.timeline.tracks = [Track(name: "Video", type: .video, clips: [clip], zIndex: 0)]

        let seek = try #require(clip.timelineStart(of: line))

        #expect(abs(seek.seconds - (3 + 3.007 / speed)) < 0.03)
        #expect(project.previewCaption(at: seek, preferring: nil)?.0.text == "later")
        let source = clip.sourceTime(atTimelineTime: seek)
        #expect(source >= line.startTime && source < line.endTime, "The transcript highlights the clicked line")
    }
}

@Suite("Edits keep the user's work", .serialized)
@MainActor
struct EditsKeepWorkTests {
    private func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600) }

    private func open(_ clip: VideoClip, type: TrackType = .video, locked: Bool = false) throws -> ProjectState {
        let state = ProjectState()
        state.startNewProject()
        var project = try #require(state.currentProject)
        var track = Track(name: "Track", type: type, clips: [clip], zIndex: 0)
        track.isLocked = locked
        project.timeline.tracks = [track]
        state.currentProject = project
        return state
    }

    enum Refusal: CaseIterable { case lockedVideoTrack, lockedAudioTrack, cleanUpRunning }

    @Test("A refused Delete from Disk keeps the clip and its file", arguments: Refusal.allCases)
    func refusedDeleteKeepsFile(refusal: Refusal) async throws {
        let folder = try TestMedia.makeTempDirectory("RefusedDelete")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("take.mov")
        try Data("take".utf8).write(to: file)
        let clip = VideoClip(url: file, duration: time(5))
        let state = try open(
            clip, type: refusal == .lockedAudioTrack ? .audio : .video, locked: refusal != .cleanUpRunning)
        if refusal == .cleanUpRunning { _ = state.beginTransaction() }

        state.deleteClipFile(clip)
        // The file is trashed in a background Task; give it time to show up.
        try await Task.sleep(for: .milliseconds(300))

        let clips = try #require(state.currentProject?.timeline.tracks.first?.clips)
        #expect(clips.map(\.id) == [clip.id])
        #expect(clips.first?.isMissing == false)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test("Delete from Disk keeps a file that another project uses, also after a move in Finder", arguments: [false, true])
    func otherProjectsFileIsKept(moved: Bool) async throws {
        let folder = try TestMedia.makeTempDirectory("SharedFile")
        defer { try? FileManager.default.removeItem(at: folder) }
        var file = folder.appendingPathComponent("take.mov")
        try Data("take".utf8).write(to: file)
        var clip = VideoClip(url: file, duration: time(5))
        clip.bookmarkData = try ServiceContainer.shared.projectFileManager.createBookmark(for: file)
        let other = duplicate(clip)
        if moved {
            // Only the open project learns the new path.
            let target = folder.appendingPathComponent("renamed.mov")
            try FileManager.default.moveItem(at: file, to: target)
            (file, clip.url) = (target, target)
        }
        let store = ProjectStore(rootDirectory: folder)
        let state = ProjectState(projectStore: store)
        state.startNewProject()
        var openProject = try #require(state.currentProject)
        openProject.timeline.tracks = [Track(name: "Track", type: .video, clips: [clip], zIndex: 0)]
        state.currentProject = openProject
        state.projects.append(other)
        try await store.saveProject(other)

        state.deleteClipFile(clip)
        try await Task.sleep(for: .milliseconds(300))

        #expect(state.currentProject?.timeline.tracks.first?.clips.isEmpty == true)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test("Delete from Disk refuses when a project file is missing")
    func missingProjectStopsDelete() async throws {
        let folder = try TestMedia.makeTempDirectory("MissingProject")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("take.mov")
        try Data("take".utf8).write(to: file)
        let clip = VideoClip(url: file, duration: time(5))
        let store = ProjectStore(rootDirectory: folder)
        let state = ProjectState(projectStore: store)
        state.startNewProject()
        var project = try #require(state.currentProject)
        project.timeline.tracks = [Track(name: "Track", type: .video, clips: [clip], zIndex: 0)]
        state.currentProject = project

        var other = VideoProject(name: "Other")
        other.timeline.tracks = [Track(
            name: "Track",
            type: .video,
            clips: [VideoClip(url: folder.appendingPathComponent("other.mov"), duration: time(5))],
            zIndex: 0
        )]
        try await store.saveProject(other)
        state.projects = [other]
        try FileManager.default.removeItem(at: store.fileURL(for: other))

        state.deleteClipFile(clip)
        try await Task.sleep(for: .milliseconds(300))

        #expect(state.currentProject?.timeline.tracks.first?.clips.map(\.id) == [clip.id])
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test("Delete from Disk refuses when a project file cannot be decoded")
    func unreadableProjectStopsDelete() async throws {
        let folder = try TestMedia.makeTempDirectory("UnreadableProject")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("take.mov")
        try Data("take".utf8).write(to: file)
        let clip = VideoClip(url: file, duration: time(5))
        let store = ProjectStore(rootDirectory: folder)
        let state = ProjectState(projectStore: store)
        state.startNewProject()
        var project = try #require(state.currentProject)
        project.timeline.tracks = [Track(name: "Track", type: .video, clips: [clip], zIndex: 0)]
        state.currentProject = project

        let badProject = VideoProject(name: "Bad")
        try Data("not a project".utf8).write(to: store.fileURL(for: badProject))

        state.deleteClipFile(clip)
        try await Task.sleep(for: .milliseconds(300))

        #expect(state.currentProject?.timeline.tracks.first?.clips.map(\.id) == [clip.id])
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test("Delete from Disk refuses after a corrupt project was quarantined")
    func quarantinedProjectStopsDelete() async throws {
        let folder = try TestMedia.makeTempDirectory("QuarantinedProject")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("take.mov")
        try Data("take".utf8).write(to: file)
        let clip = VideoClip(url: file, duration: time(5))
        let store = ProjectStore(rootDirectory: folder)
        let state = ProjectState(projectStore: store)
        state.startNewProject()
        var project = try #require(state.currentProject)
        project.timeline.tracks = [Track(name: "Track", type: .video, clips: [clip], zIndex: 0)]
        state.currentProject = project

        let badProject = VideoProject(name: "Bad")
        try Data("not a project".utf8).write(to: store.fileURL(for: badProject))
        _ = try await store.loadProjects()
        let quarantine = folder.appendingPathComponent(".quarantine", isDirectory: true)
        let quarantined = try FileManager.default.contentsOfDirectory(
            at: quarantine, includingPropertiesForKeys: nil)
        #expect(quarantined.contains { $0.lastPathComponent.contains(".svproj") })

        state.deleteClipFile(clip)
        try await Task.sleep(for: .milliseconds(300))

        #expect(state.currentProject?.timeline.tracks.first?.clips.map(\.id) == [clip.id])
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test("Delete from Disk trashes a normally saved project's file")
    func savedProjectFileIsDeleted() async throws {
        let folder = try TestMedia.makeTempDirectory("SavedProjectDelete")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("take.mov")
        try Data("take".utf8).write(to: file)
        let clip = VideoClip(url: file, duration: time(5))
        let store = ProjectStore(rootDirectory: folder)
        let state = ProjectState(projectStore: store)
        state.startNewProject()
        var project = try #require(state.currentProject)
        project.timeline.tracks = [Track(name: "Track", type: .video, clips: [clip], zIndex: 0)]
        state.currentProject = project
        state.projects = [project]
        state.saveProject(project)
        await state.finishSaving()

        state.deleteClipFile(clip)
        try await Task.sleep(for: .milliseconds(300))

        #expect(state.currentProject?.timeline.tracks.first?.clips.isEmpty == true)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    private func startEnhancing(_ clip: VideoClip, isolation: Bool, in state: ProjectState) async throws {
        if isolation {
            state.updateClipVoiceIsolation(clipId: clip.id, enabled: true)
        } else {
            Task { await state.enhanceAudio(for: clip) }
        }
        await Task.yield()
        try #require(state.getClip(by: clip.id)?.enhancedAudioURL == nil, "Must still be running")
    }

    @Test("Edits made while Enhance Audio or Voice Isolation runs are kept", arguments: [false, true])
    func enhancementKeepsEdits(isolation: Bool) async throws {
        let folder = try TestMedia.makeTempDirectory("Enhance")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("voice.wav")
        try TestMedia.writeToneAndSilence([(isTone: true, seconds: 4)], to: file)
        let clip = VideoClip(url: file, duration: time(4))
        let state = try open(clip)
        try await startEnhancing(clip, isolation: isolation, in: state)

        state.currentProject?.timeline.tracks.insert(Track(name: "New", type: .video, clips: [], zIndex: 1), at: 0)
        state.updateClipVolume(clipId: clip.id, volume: 0.4)

        #expect(try await eventually(timeout: .seconds(10)) { state.getClip(by: clip.id)?.enhancedAudioURL != nil })
        #expect(state.getClip(by: clip.id)?.volume == 0.4)
        #expect(state.currentProject?.timeline.tracks.count == 2)
        if let made = state.getClip(by: clip.id)?.enhancedAudioURL { try? FileManager.default.removeItem(at: made) }
    }

    @Test("Opening another project while enhancement runs leaves that project alone", arguments: [false, true])
    func enhancementLeavesOtherProjectAlone(isolation: Bool) async throws {
        let folder = try TestMedia.makeTempDirectory("EnhanceSwitch")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("voice.wav")
        try TestMedia.writeToneAndSilence([(isTone: true, seconds: 4)], to: file)
        let clip = VideoClip(url: file, duration: time(4))
        let state = try open(clip)
        try await startEnhancing(clip, isolation: isolation, in: state)

        // Duplicate Project keeps clip ids.
        let other = duplicate(clip)
        state.openProject(other)
        try await Task.sleep(for: .seconds(2))

        #expect(state.currentProject?.id == other.id)
        #expect(state.getClip(by: clip.id)?.enhancedAudioURL == nil)
    }

    private func duplicate(_ clip: VideoClip) -> VideoProject {
        var other = VideoProject(name: "Copy")
        other.timeline.tracks = [Track(name: "Track", type: .video, clips: [clip], zIndex: 0)]
        return other
    }

    @Test("Finished enhancement is dropped if Voice Isolation was turned off or the clip got another file", arguments: [false, true])
    func lateEnhancementIsDropped(relinked: Bool) async throws {
        let folder = try TestMedia.makeTempDirectory("EnhanceLate")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("voice.wav")
        try TestMedia.writeToneAndSilence([(isTone: true, seconds: 4)], to: file)
        let clip = VideoClip(url: file, duration: time(4))
        let state = try open(clip)
        try await startEnhancing(clip, isolation: true, in: state)

        if relinked {
            let second = folder.appendingPathComponent("second.wav")
            try FileManager.default.copyItem(at: file, to: second)
            state.relinkClip(clip, to: second)
        } else {
            state.updateClipVoiceIsolation(clipId: clip.id, enabled: false)
        }
        try await Task.sleep(for: .seconds(2))

        #expect(state.getClip(by: clip.id)?.enhancedAudioURL == nil)
    }

    @Test("Clean Up neither redoes a cut undone while it ran nor touches a copy opened meanwhile", arguments: [false, true])
    func cleanUpRespectsChanges(opensCopy: Bool) async throws {
        let folder = try TestMedia.makeTempDirectory("CleanUpUndo")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("voice.wav")
        try TestMedia.writeToneAndSilence(
            [(isTone: true, seconds: 3), (isTone: false, seconds: 2), (isTone: true, seconds: 3)], to: file)
        var clip = VideoClip(url: file, duration: time(8))
        clip.removedRanges = opensCopy ? [] : [CodableTimeRange(CMTimeRange(start: time(1), duration: time(1)))]
        let state = try open(clip)
        let run = Task { await state.performMagicFix(for: clip, options: .minimal) }
        try #require(try await eventually { state.isProcessing })

        if opensCopy {
            state.openProject(duplicate(clip))
        } else {
            state.currentProject?.timeline.tracks[0].clips[0].removedRanges = []
        }
        await run.value

        #expect(state.getClip(by: clip.id)?.removedRanges.isEmpty == true)
    }

    @Test("Work that started in one project leaves a duplicate opened meanwhile alone")
    func lateWorkSkipsDuplicate() async throws {
        let folder = try TestMedia.makeTempDirectory("LateWork")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("voice.wav")
        try TestMedia.writeToneAndSilence([(isTone: true, seconds: 4)], to: file)
        var clip = VideoClip(url: file, duration: time(4))
        clip.captions = [Caption(text: "um", startTime: time(1), endTime: time(2))]
        // The open project is the duplicate; the work below started in the original.
        let state = try open(clip)
        let original = UUID()

        await state.removeFillerWordsInternal(from: clip, in: original)
        #expect(state.getClip(by: clip.id)?.removedRanges.isEmpty == true)

        await state.enhanceAudio(for: clip, in: original)
        #expect(state.getClip(by: clip.id)?.enhancedAudioURL == nil)

        #expect(try await state.generateCaptions(for: clip, in: original) == 0)
        #expect(state.getClip(by: clip.id)?.captions == clip.captions)

        // The same calls do work in the project they started in.
        let open = try #require(state.currentProject?.id)
        await state.removeFillerWordsInternal(from: clip, in: open)
        #expect(state.getClip(by: clip.id)?.removedRanges.isEmpty == false)
    }

    @Test("Analyze + Apply Crop uses the shape picked on screen")
    func cropUsesSelectedAspectRatio() async throws {
        let folder = try TestMedia.makeTempDirectory("CropShape")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("take.mov")
        try await TestMedia.writeVideo(to: file, width: 320, height: 180, fps: 10, frameCount: 10)
        let clip = VideoClip(url: file, duration: time(1))
        let state = try open(clip)
        let open = try #require(state.currentProject?.id)

        #expect(await state.applySmartCrop(to: clip, in: open, targetAspectRatio: 1.0))
        let squareScale = try #require(state.getClip(by: clip.id)?.keyframeAnimation?[.scale]?.keyframes.first?.value)
        #expect(squareScale == 16.0 / 9.0, "A square target needs a 16:9 crop, not 9:16")
        #expect(state.currentProject?.outputAspectRatio == 1.0)
        #expect(state.currentProject?.previewRenderSize == CGSize(width: 1080, height: 1080))
        #expect(SaneExportSettings(resolution: .hd1080, customAspectRatio: 1.0).renderSize == CGSize(width: 1080, height: 1080))

        #expect(await state.applySmartCrop(to: clip, in: open, targetAspectRatio: 16.0 / 9.0))
        let wideScale = try #require(state.getClip(by: clip.id)?.keyframeAnimation?[.scale]?.keyframes.first?.value)
        #expect(wideScale == 1.0, "A 16:9 target should keep the whole frame")
        #expect(state.currentProject?.previewRenderSize == CGSize(width: 1920, height: 1080))

        #expect(await state.applySmartCrop(to: clip, in: open, targetAspectRatio: 21.0 / 9.0))
        let cinemaScale = try #require(state.getClip(by: clip.id)?.keyframeAnimation?[.scale]?.keyframes.first?.value)
        #expect(abs(cinemaScale - 21.0 / 16.0) < 0.0001, "A 21:9 target should crop the top and bottom")
        #expect(state.currentProject?.previewRenderSize == CGSize(width: 2520, height: 1080))
        #expect(SaneExportSettings(resolution: .hd1080, customAspectRatio: 21.0 / 9.0).renderSize == CGSize(width: 2520, height: 1080))
    }

    @Test("A crop wider than the source keeps horizontal position centered")
    func wideCropHasNoHorizontalPan() {
        let state = ProjectState()
        let saliency = SaliencyResult(
            attentionPoint: CGPoint(x: 0.95, y: 0.5),
            attentionRect: .zero,
            objectnessRect: nil,
            confidence: 1
        )
        let keyframes = state.buildSmartCropKeyframes(
            from: [time(1): saliency],
            targetAspectRatio: 21.0 / 9.0,
            sourceAspectRatio: 16.0 / 9.0
        )

        #expect(keyframes[.positionX]?.keyframes.first?.value == 0)
    }

    @Test("Analyze + Apply Crop leaves a duplicate opened meanwhile alone")
    func cropSkipsDuplicate() async throws {
        let folder = try TestMedia.makeTempDirectory("LateCrop")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("take.mov")
        try await TestMedia.writeVideo(to: file, width: 320, height: 180, fps: 10, frameCount: 10)
        let clip = VideoClip(url: file, duration: time(1))
        let state = try open(clip)
        let open = try #require(state.currentProject?.id)

        // The open project is the duplicate; the crop was asked for in the original.
        #expect(await state.applySmartCrop(to: clip, in: UUID()) == false)
        #expect(state.getClip(by: clip.id)?.keyframeAnimation == clip.keyframeAnimation)

        #expect(await state.applySmartCrop(to: clip, in: open))
        #expect(state.getClip(by: clip.id)?.keyframeAnimation != clip.keyframeAnimation)
    }

    @Test("Refined text skips lines edited or deleted while it was written")
    func refineKeepsNewerEdits() throws {
        var clip = VideoClip(url: URL(fileURLWithPath: "/tmp/talk.mov"), duration: time(12))
        clip.captions = ["one", "two", "three"].enumerated().map { index, text in
            Caption(text: text, startTime: time(Double(index) * 3), endTime: time(Double(index) * 3 + 3))
        }
        let state = try open(clip)
        var refined = clip.captions
        for index in refined.indices { refined[index].text += "." }
        var edited = [clip.captions[0], clip.captions[1]]
        edited[1].text = "TWO"
        state.updateCaptions(edited, for: clip)

        state.applyRefinedText(refined, replacing: clip.captions, for: clip, projectId: state.currentProject?.id)

        #expect(state.getClip(by: clip.id)?.captions.map(\.text) == ["one.", "TWO"])
    }

    @Test("A project store without a safety implementation fails closed")
    func safetyDefaultsToNil() {
        let store = SafetyBlindProjectStore()

        #expect(store.projectsForFileSafetyCheck(knownProjects: []) == nil)
    }

    @Test("Applying keyframes for a missing clip leaves the project unchanged")
    func missingClipDoesNotApply() throws {
        let clip = VideoClip(url: URL(fileURLWithPath: "/tmp/test.mp4"), duration: time(5))
        let state = try open(clip)
        let before = state.currentProject
        let missing = VideoClip(url: URL(fileURLWithPath: "/tmp/missing.mov"), duration: time(5))

        let applied = state.applyKeyframesToClip(
            KeyframeAnimation(), clip: missing, projectId: before?.id, undoName: "Test")

        #expect(!applied)
        #expect(state.currentProject == before)
    }

    @Test("Applying keyframes for another project leaves the open project untouched")
    func otherProjectDoesNotApply() throws {
        let clip = VideoClip(url: URL(fileURLWithPath: "/tmp/test.mp4"), duration: time(5))
        let state = try open(clip)
        let owner = try #require(state.currentProject)
        var other = VideoProject(name: "Other")
        other.timeline.tracks = [Track(name: "Track", type: .video, clips: [clip], zIndex: 0)]
        state.currentProject = other

        let applied = state.applyKeyframesToClip(
            KeyframeAnimation(), clip: clip, projectId: owner.id, undoName: "Test")

        #expect(!applied)
        #expect(state.currentProject == other)
    }

    enum StaleEdit: CaseIterable { case trimSilence, deleteCaptionAndVideo, editCaptions, deleteLine }

    @Test("An edit that starts from an old copy of the clip keeps newer changes", arguments: StaleEdit.allCases)
    func staleCopyKeepsNewerChanges(edit: StaleEdit) throws {
        var clip = VideoClip(url: URL(fileURLWithPath: "/tmp/talk.mov"), duration: time(12))
        clip.captions = [
            Caption(text: "one", startTime: time(0), endTime: time(3)),
            Caption(text: "two", startTime: time(3), endTime: time(6))
        ]
        let state = try open(clip)
        state.updateClipVolume(clipId: clip.id, volume: 0.4)
        let line = CMTimeRange(start: time(3), end: time(6))

        switch edit {
        case .trimSilence: state.applySilenceRemoval(to: clip, silentRanges: [line])
        case .deleteCaptionAndVideo: state.deleteCaptionAndRange(clip.captions[1], from: clip)
        case .editCaptions: state.updateCaptions([clip.captions[0]], for: clip)
        case .deleteLine: state.removeRange(line, from: clip)
        }

        let edited = try #require(state.getClip(by: clip.id))
        #expect(edited.volume == 0.4)
        #expect(edited.removedRanges.count == (edit == .editCaptions ? 0 : 1), "The edit itself still happened")
    }
}

private final class SafetyBlindProjectStore: ProjectStoreProtocol, @unchecked Sendable {
    func loadProjects() async throws -> [VideoProject] { [] }
    func saveProject(_ project: VideoProject) async throws {}
    func deleteProject(_ project: VideoProject) async throws {}
    func recentProjects(limit: Int) async throws -> [VideoProject] { [] }
    func fileURL(for project: VideoProject) -> URL {
        URL(fileURLWithPath: "/tmp/\(project.id.uuidString).svproj")
    }
}
