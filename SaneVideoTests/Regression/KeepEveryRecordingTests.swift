// Ways a take used to get lost: a slow or failed finish deleted it, Quit did not wait for it, a stop nobody
// pressed threw its path away, and a crash left a file that would not open.

import AVFoundation
import CoreMedia
import Foundation
@testable import SaneVideo
import Testing

@Suite("A recording's file survives")
@RecordingActor
struct RecordingFileSurvivalTests {
    private static let size = CGSize(width: 320, height: 240)

    /// Feeds made-up frames, and a tone if asked, as fast as the writer takes them.
    private func write(seconds: Int, withMic: Bool, to writer: VideoWriter) async throws {
        writer.startSession(at: .zero)
        var audioFrame = 0
        for index in 0 ..< seconds * 30 {
            let time = CMTime(value: CMTimeValue(index), timescale: 30)
            let pixels = try TestMedia.pixelBuffer(width: 320, height: 240, gray: UInt8(40 + index % 180))
            let sample = try TestMedia.videoSampleBuffer(pixels, at: time, frameDuration: CMTime(value: 1, timescale: 30))
            for _ in 0 ..< 2000 {
                if writer.writeVideo(sampleBuffer: sample, presentationTime: time, source: .camera) { break }
                try await Task.sleep(for: .milliseconds(1))
            }
            // The microphone is muted for the last part, so its track falls behind the picture.
            while withMic, audioFrame < min((index + 1) * 1600, 8 * 48000) {
                let pcm = try TestMedia.pcmSampleBuffer(frames: 1600, startFrame: audioFrame)
                if writer.writeMicAudio(sampleBuffer: pcm) { audioFrame += 1600 } else { try await Task.sleep(for: .milliseconds(1)) }
            }
            if index % 30 == 0 { try await Task.sleep(for: .milliseconds(5)) }
        }
    }

    @Test("A take cut off by a crash or power cut still opens and plays up to the last ten seconds")
    func cutOffTakeStillPlays() async throws {
        let folder = try TestMedia.makeTempDirectory("CutOff")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("take.mp4")
        let writer = VideoWriter(targetSize: Self.size)
        try writer.start(outputURL: url, targetFrameRate: 30)
        try await write(seconds: 25, withMic: true, to: writer)

        // What is on disk now is what a crash would leave.
        let copy = folder.appendingPathComponent("left-behind.mp4")
        var length = 0.0
        for _ in 0 ..< 50 where length < 19 {
            try? FileManager.default.removeItem(at: copy)
            try FileManager.default.copyItem(at: url, to: copy)
            length = await (try? AVURLAsset(url: copy).load(.duration).seconds) ?? 0
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(length >= 19, "only \(length) of 25 seconds can be opened")
        #expect(try await AVURLAsset(url: copy).load(.isPlayable))

        // A normal finish still gives the whole take.
        let finished = try #require(await writer.finish())
        #expect(try await abs(AVURLAsset(url: finished).load(.duration).seconds - 25) < 0.2)
    }

    @Test("A take made without sound stays without sound")
    func silentTakeHasNoSoundTrack() async throws {
        let folder = try TestMedia.makeTempDirectory("NoSound")
        defer { try? FileManager.default.removeItem(at: folder) }
        let writer = VideoWriter(targetSize: Self.size)
        try writer.start(outputURL: folder.appendingPathComponent("take.mp4"), targetFrameRate: 30)
        try await write(seconds: 5, withMic: false, to: writer)
        let finished = try #require(await writer.finish())
        #expect(try await AVURLAsset(url: finished).loadTracks(withMediaType: .audio).isEmpty)
    }

    @Test("When macOS cannot finish the file, the take is kept and not deleted")
    func failedFinishKeepsTheFile() async throws {
        let folder = try TestMedia.makeTempDirectory("FailedFinish")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("take.mp4")
        let writer = VideoWriter(targetSize: Self.size, finishWriting: { _, done in done() })
        try writer.start(outputURL: url, targetFrameRate: 30)
        try await write(seconds: 1, withMic: false, to: writer)
        _ = await writer.finish()
        #expect(FileManager.default.fileExists(atPath: url.path))
    }
}

@Suite("Every stop keeps the take", .serialized)
@MainActor
struct EveryStopKeepsTheTakeTests {
    private func recordingApp(waitsForStart: Bool = true) async throws -> AppState {
        let permissions = PermissionManagerProtocolMock(
            cameraStatus: .granted, microphoneStatus: .granted, screenRecordingStatus: .granted)
        permissions.verifyPermissionsForRecordingHandler = { _, _, _ in true }
        let camera = CameraServiceProtocolMock()
        camera.startHandler = {}
        camera.stopHandler = {}
        let state = RecordingState(cameraService: camera, permissionManager: permissions)
        state.shouldSkipCountdown = true
        let app = AppState(recordingState: state)
        state.startRecording(isScreenSharing: false)
        let engine = try #require(state.engine)
        if waitsForStart { #expect(try await eventually { await engine.isRecording }) }
        return app
    }

    @Test("Stop and then Quit both get the finished file", arguments: [false, true])
    func everyCallerGetsTheFile(whileStarting: Bool) async throws {
        let app = try await recordingApp(waitsForStart: !whileStarting)
        let callers = (0 ..< 2).map { _ in
            Task { @MainActor in
                await withCheckedContinuation { done in
                    app.recordingState.stopRecording { done.resume(returning: $0) }
                }
            }
        }
        let urls = await [callers[0].value, callers[1].value]
        let url = try #require(urls[0])
        #expect(urls[1] == url)
        #expect(FileManager.default.fileExists(atPath: url.path))
        try? FileManager.default.removeItem(at: url)
    }

    @Test("Quitting during a take saves it as a project first")
    func quitMakesAProject() async throws {
        let app = try await recordingApp()
        await app.finishRecordingBeforeQuit()
        #expect(!app.recordingState.isRecording)
        let url = try #require(app.projectState.currentProject?.timeline.tracks.flatMap(\.clips).first?.url)
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(RecordingInProgress.url == nil)
        try? FileManager.default.removeItem(at: url)
    }

    @Test("A full disk or a camera fault ends the take and keeps it as a project", arguments: ["disk", "camera"])
    func selfStopKeepsTheTake(cause: String) async throws {
        let app = try await recordingApp()
        app.cameraEnabled = true
        let fault = NSError(domain: "Test", code: 1, userInfo: [NSLocalizedDescriptionKey: "made-up fault"])
        if cause == "disk" {
            app.recordingState.engine?.diskSpaceMonitor.onLowDiskSpace?(fault)
        } else {
            NotificationCenter.default.post(
                name: AVCaptureSession.runtimeErrorNotification, object: nil, userInfo: [AVCaptureSessionErrorKey: fault])
        }
        #expect(try await eventually { app.recordingImportTask != nil }, "the take was not handed over")
        await app.recordingImportTask?.value
        #expect(!app.recordingState.isRecording)
        #expect(!app.cameraEnabled)
        let url = try #require(app.projectState.currentProject?.timeline.tracks.flatMap(\.clips).first?.url)
        try? FileManager.default.removeItem(at: url)
    }

    @Test("The microphone stops when the take ends")
    func microphoneStops() async throws {
        let app = try await recordingApp()
        let engine = try #require(app.recordingState.engine)
        engine.audioService.isRunning = true
        if let url = await engine.stopRecording() { try? FileManager.default.removeItem(at: url) }
        #expect(!engine.audioService.isRunning)
    }
}

@Suite("Quit loses nothing", .serialized)
@MainActor
struct QuitLosesNothingTests {
    @Test("A running GIF export is known to Quit, and stopping it leaves no file")
    func quitKnowsAboutExports() async throws {
        let folder = try TestMedia.makeTempDirectory("QuitExport")
        defer { try? FileManager.default.removeItem(at: folder) }
        let video = folder.appendingPathComponent("source.mp4")
        try await TestMedia.writeVideo(to: video, width: 640, height: 480, fps: 30, frameCount: 600)
        let gif = folder.appendingPathComponent("out.gif")
        let export = Task {
            try await GIFExporter.export(inputURL: video, outputURL: gif, fps: 30, width: 640, duration: 20)
        }
        #expect(try await eventually { ExportActivity.shared.isRunning })
        await ExportActivity.shared.cancelAll()
        #expect(await (try? export.value) == nil)
        #expect(try await eventually { !ExportActivity.shared.isRunning })
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["source.mp4"])
    }

    @Test("A typed script is kept as a draft, and never replaces another project's script")
    func scriptDraft() throws {
        let suite = "TeleprompterDraftTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let mine = UUID()
        var typed = SpeakerNotes()
        typed.text = "Hello and welcome."
        TeleprompterDraft.keep(typed, project: mine, in: defaults)

        var other = SpeakerNotes()
        other.text = "Another script"
        #expect(TeleprompterDraft.notes(project: mine, saved: other, in: defaults)?.text == typed.text)
        #expect(TeleprompterDraft.notes(project: UUID(), saved: SpeakerNotes(), in: defaults)?.text == typed.text)
        #expect(TeleprompterDraft.notes(project: UUID(), saved: other, in: defaults) == nil)
        TeleprompterDraft.clear(in: defaults)
        #expect(TeleprompterDraft.notes(project: mine, saved: other, in: defaults) == nil)
    }

    @Test("Quit waits for an edit that is still being saved")
    func waitsForTheLastEdit() async throws {
        let state = ProjectState()
        state.startNewProject(named: "Before")
        for name in ["One", "Two", "Last edit"] { state.renameProject(name) }
        let project = try #require(state.currentProject)
        await state.finishSaving()
        let file = state.getProjectFileURL(project)
        defer { try? FileManager.default.removeItem(at: file) }
        let saved = try JSONDecoder().decode(VideoProject.self, from: Data(contentsOf: file))
        #expect(saved.name == "Last edit")
    }
}

@Suite("Typing stays private")
struct TypedKeysTests {
    /// 0 is the A key, 8 is C, 36 is Return.
    @Test("Letters typed with Shift or Option are never saved; shortcuts and navigation keys are", arguments: [
        (["Shift"], UInt16(0), false), (["Option"], 0, false), (["Shift", "Option"], 0, false), ([], 0, false),
        (["Command"], 8, true), (["Shift", "Command"], 8, true), (["Control"], 8, true), ([], 36, true), (["Shift"], 36, true)
    ] as [([String], UInt16, Bool)])
    func savedKeys(modifiers: [String], keyCode: UInt16, isSaved: Bool) {
        #expect(ClickTrackingService.shouldCaptureKey(key: "A", modifiers: modifiers, keyCode: keyCode) == isSaved)
    }
}
