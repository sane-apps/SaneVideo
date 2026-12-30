// Ways a take used to get lost: a slow or failed finish deleted it, Quit did not wait for it, a stop nobody
// pressed threw its path away, and a crash left a file that would not open.

import AVFoundation
@preconcurrency import Combine
import CoreMedia
import Foundation
import os
@testable import SaneVideo
import Testing

@Suite("A recording's file survives")
@RecordingActor
struct RecordingFileSurvivalTests {
    private static let size = CGSize(width: 320, height: 240)

    /// Feeds made-up frames, and a tone if asked, as fast as the writer takes them.
    /// The microphone delivers nothing during `micGap`, counted in sound samples.
    private func write(seconds: Int, withMic: Bool, systemTone: Bool = false, micGap: Range<Int> = 0 ..< 0, to writer: VideoWriter) async throws {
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
            if systemTone, index < 60 {
                let pcm = try TestMedia.pcmSampleBuffer(frames: 1600, startFrame: index * 1600)
                for _ in 0 ..< 2000 {
                    if writer.writeSystemAudio(sampleBuffer: pcm) { break }
                    try await Task.sleep(for: .milliseconds(1))
                }
            }
            // The microphone is muted for the last part, so its track falls behind the picture.
            while withMic, audioFrame < min((index + 1) * 1600, 8 * 48000) {
                if micGap.contains(audioFrame) { audioFrame = micGap.upperBound; continue }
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

    @Test("A silent camera take finishes with every configured track covered", arguments: [false, true])
    func silentCameraTake(micEnabled: Bool) async throws {
        let folder = try TestMedia.makeTempDirectory("NoSound")
        defer { try? FileManager.default.removeItem(at: folder) }
        let writer = VideoWriter(targetSize: Self.size, includesMicrophone: micEnabled)
        try writer.start(outputURL: folder.appendingPathComponent("take.mp4"), targetFrameRate: 30)
        try await write(seconds: 12, withMic: false, to: writer)
        // finish returns a URL only for .completed with no writer error.
        let finished = try #require(await writer.finish())
        let asset = AVURLAsset(url: finished)
        #expect(try await abs(asset.load(.duration).seconds - 12) < 0.1)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        #expect(tracks.count == (micEnabled ? 2 : 1))
        for track in tracks {
            let range = try await track.load(.timeRange)
            #expect(abs(range.start.seconds) < 0.1)
            #expect(abs(range.duration.seconds - 12) < 0.1)
        }
    }

    @Test("Clean Up keeps silent takes and hears system sound behind a muted mic", arguments: [false, true])
    func cleanUpMutedTake(systemTone: Bool) async throws {
        let folder = try TestMedia.makeTempDirectory("MutedMic")
        defer { try? FileManager.default.removeItem(at: folder) }
        let writer = VideoWriter(targetSize: Self.size)
        try writer.start(outputURL: folder.appendingPathComponent("take.mp4"), targetFrameRate: 30)
        try await write(seconds: 5, withMic: false, systemTone: systemTone, to: writer)
        let finished = try #require(await writer.finish())
        let clip = VideoClip(url: finished, duration: CMTime(value: 5, timescale: 1))
        try await Self.checkCleanUp(clip, systemTone: systemTone)
        if !systemTone {
            try await Self.checkRemoveSilence(clip)
            var config = SilenceDetector.Configuration.default
            config.maxProcessingTime = 0
            do {
                _ = try await SilenceDetector().detectSilence(in: clip, config: config)
                Issue.record("An expired scan must throw instead of returning cuts")
            } catch let error as URLError {
                #expect(error.code == .timedOut)
            }
        }
    }

    @MainActor
    private static func checkRemoveSilence(_ clip: VideoClip) async throws {
        let state = ProjectState()
        var project = VideoProject()
        project.timeline.tracks = [Track(name: "Video", type: .video, clips: [clip], zIndex: 0)]
        state.currentProject = project
        state.removeSilence(from: clip)
        let toast = ServiceContainer.shared.toastManager
        for _ in 0 ..< 400 {
            if !state.isProcessing, toast.toastMessage == "No speech found" { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let updated = state.getClip(by: clip.id)
        #expect(updated?.duration.seconds == 5)
        #expect(updated?.removedRanges.isEmpty == true)
        #expect(toast.toastMessage == "No speech found")
        await state.cleanProjectAudio()
        #expect(state.getClip(by: clip.id)?.removedRanges.isEmpty == true)
    }

    @MainActor
    private static func checkCleanUp(_ clip: VideoClip, systemTone: Bool) async throws {
        var preparedCaptions = false
        var noSpeech = false
        let keep = try await MagicFixService.applyMagicFix(
            to: clip, options: .minimal,
            prepareCaptions: { source in
                preparedCaptions = true
                return source
            },
            onNoSpeech: { noSpeech = true }
        ) { _, _ in }
        #expect(noSpeech == !systemTone)
        #expect(preparedCaptions == systemTone)
        let seconds = keep.reduce(0.0) { $0 + $1.duration.seconds }
        if systemTone {
            #expect(keep.first?.start == .zero)
            #expect(seconds >= 1.9 && seconds < 2.5)
        } else {
            #expect(seconds == 5)
        }
    }

    @Test("Every audio track reaches the last video frame", arguments: [5, 12])
    func audioTails(seconds: Int) async throws {
        let folder = try TestMedia.makeTempDirectory("AudioTails")
        defer { try? FileManager.default.removeItem(at: folder) }
        let writer = VideoWriter(targetSize: Self.size)
        try writer.start(outputURL: folder.appendingPathComponent("take.mp4"), targetFrameRate: 30)
        try await write(seconds: seconds, withMic: true, micGap: 96000 ..< 144_000, to: writer)
        let finished = try #require(await writer.finish())
        let asset = AVURLAsset(url: finished)
        let video = try await asset.loadTracks(withMediaType: .video)
        let duration = try await video.first?.load(.timeRange).duration.seconds ?? 0
        #expect(abs(duration - Double(seconds)) < 0.04)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        #expect(tracks.count == 2)
        for track in tracks {
            let length = try await track.load(.timeRange).duration.seconds
            #expect(abs(length - duration) <= 1600.0 / 48000)
        }
    }

    @Test("Sound that goes missing for a moment does not pull later sound ahead of the picture")
    func gapInSoundKeepsItsPlace() async throws {
        let folder = try TestMedia.makeTempDirectory("SoundGap")
        defer { try? FileManager.default.removeItem(at: folder) }
        let writer = VideoWriter(targetSize: Self.size)
        try writer.start(outputURL: folder.appendingPathComponent("take.mp4"), targetFrameRate: 30)
        try await write(seconds: 5, withMic: true, micGap: 96000 ..< 144_000, to: writer)
        let finished = try #require(await writer.finish())
        let sound = try #require(await AVURLAsset(url: finished).loadTracks(withMediaType: .audio).first)
        let length = try await sound.load(.timeRange).duration.seconds
        #expect(abs(length - 5) < 0.1, "5 seconds of picture, \(length) of sound")
    }

    @Test("Sound that arrives while the recorder is busy still reaches the file", arguments: ["computer", "microphone"])
    func noSoundIsDropped(from source: String) async throws {
        let screen = await MockScreenRecorder(), audio = await AudioService(permissionManager: PermissionManager())
        let engine = await RecordingEngine(
            cameraService: CameraServiceProtocolMock(), audioService: audio, screenRecorder: screen)
        let writer = VideoWriterProtocolMock()
        writer.isWriting = true
        let written = OSAllocatedUnfairLock(initialState: 0)
        writer.writeMicAudioHandler = { _ in written.withLock { $0 += 1 }; return true }
        writer.writeSystemAudioHandler = { _ in written.withLock { $0 += 1 }; return true }
        engine.videoWriter = writer
        engine.isRecording = true
        engine.currentSource = .screen

        let subject = source == "computer" ? screen.audioSampleBufferSubject : audio.sampleBufferSubject
        var next = 1
        func send() throws {
            subject.send(try TestMedia.pcmSampleBuffer(frames: 960, startFrame: next * 960))
            next += 1
        }
        // The engine starts listening a moment after it is made.
        for _ in 0 ..< 200 where written.withLock({ $0 }) == 0 {
            try send()
            try await Task.sleep(for: .milliseconds(10))
        }
        let before = written.withLock { $0 }
        #expect(before > 0)
        // This test holds the recorder, as a slow video frame would, while a second of sound arrives.
        for _ in 0 ..< 50 { try send() }
        let all = try await eventually { written.withLock { $0 } == before + 50 }
        #expect(all, "\(written.withLock { $0 } - before) of 50 pieces of sound were written")
    }

    @Test("Screen callbacks without pixels do not consume a frame slot")
    func emptyScreenCallback() async throws {
        let screen = await MockScreenRecorder()
        let count = OSAllocatedUnfairLock(initialState: 0)
        let subscription = screen.sampleBufferSubject.sink { _ in count.withLock { $0 += 1 } }
        defer { subscription.cancel() }
        screen.publishScreenSample(try TestMedia.pcmSampleBuffer(frames: 960, startFrame: 0))
        #expect(count.withLock { $0 } == 0)
        let pixels = try TestMedia.pixelBuffer(width: 320, height: 240, gray: 100)
        screen.publishScreenSample(try TestMedia.videoSampleBuffer(
            pixels, at: .zero, frameDuration: CMTime(value: 1, timescale: 30)))
        #expect(count.withLock { $0 } == 1)
    }

    @Test("A short burst of screen frames survives a busy recorder")
    func screenFramesWaitForWriter() async throws {
        let screen = await MockScreenRecorder()
        let engine = await RecordingEngine(
            cameraService: CameraServiceProtocolMock(),
            audioService: AudioService(permissionManager: PermissionManager()), screenRecorder: screen)
        let writer = VideoWriterProtocolMock()
        writer.isWriting = true
        let written = OSAllocatedUnfairLock(initialState: 0)
        writer.writeVideoHandler = { _, _, _ in written.withLock { $0 += 1 }; return true }
        engine.videoWriter = writer
        engine.isRecording = true
        engine.currentSource = .screen
        let pixels = try TestMedia.pixelBuffer(width: 320, height: 240, gray: 100)
        let step = CMTime(value: 1, timescale: 30)
        var frame: Int64 = 1
        func send() throws {
            let time = CMTime(value: frame, timescale: 30)
            screen.sampleBufferSubject.send(try TestMedia.videoSampleBuffer(pixels, at: time, frameDuration: step))
            frame += 1
        }
        for _ in 0 ..< 200 where written.withLock({ $0 }) == 0 {
            try send()
            try await Task.sleep(for: .milliseconds(10))
        }
        let before = written.withLock { $0 }
        try #require(before > 0)
        for _ in 0 ..< 3 { try send() }
        let all = try await eventually { written.withLock { $0 } == before + 3 }
        #expect(all, "All three screen frames should reach the writer")
    }

    @Test("A writer that fails mid-take reports one error instead of dropping everything", arguments: ["picture", "mic", "system"])
    func failedWriterReportsOnce(sample: String) async throws {
        let engine = await RecordingEngine(
            cameraService: CameraServiceProtocolMock(),
            audioService: AudioService(permissionManager: PermissionManager()), screenRecorder: MockScreenRecorder())
        let errors = OSAllocatedUnfairLock(initialState: 0)
        await MainActor.run { engine.onError = { _ in errors.withLock { $0 += 1 } } }
        // The mock is not writing, as when AVAssetWriter has failed.
        engine.videoWriter = VideoWriterProtocolMock()
        engine.isRecording = true
        engine.currentSource = .screen
        let step = CMTime(value: 1, timescale: 30)
        for index in 0 ..< 3 {
            switch sample {
            case "picture":
                let pixels = try TestMedia.pixelBuffer(width: 320, height: 240, gray: 100)
                let time = CMTime(value: CMTimeValue(index + 1), timescale: 30)
                engine.processSample(try TestMedia.videoSampleBuffer(pixels, at: time, frameDuration: step), source: .screen)
            case "mic":
                engine.processAudioSample(try TestMedia.pcmSampleBuffer(frames: 1600, startFrame: index * 1600))
            default:
                engine.processSystemAudioSample(try TestMedia.pcmSampleBuffer(frames: 1600, startFrame: index * 1600))
            }
        }
        #expect(try await eventually(timeout: .seconds(1)) { errors.withLock { $0 } > 0 })
        try await Task.sleep(for: .milliseconds(50))
        #expect(errors.withLock { $0 } == 1)
    }

    @Test("Finishing a take can take more than thirty seconds")
    func slowFinishKeepsTheFile() async throws {
        struct PendingWriter: @unchecked Sendable {
            let asset: AVAssetWriter
        }
        let folder = try TestMedia.makeTempDirectory("SlowFinish")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("take.mp4")
        // While the OS finish call below is held, every wait the writer asks for ends at once. A limit of any
        // length, in one wait or thousands of short ones, then runs out while the file still lacks its index.
        let held = OSAllocatedUnfairLock(initialState: false)
        let released = OSAllocatedUnfairLock(initialState: false)
        let writer = VideoWriter(targetSize: Self.size, finishWriting: { asset, done in
            let pending = PendingWriter(asset: asset)
            held.withLock { $0 = true }
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
                released.withLock { $0 = true }
                pending.asset.finishWriting(completionHandler: done)
            }
        }, sleep: { asked in
            if held.withLock({ $0 }) { await Task.yield() } else { try await Task.sleep(for: asked) }
        })
        try writer.start(outputURL: url, targetFrameRate: 30)
        try await write(seconds: 1, withMic: false, to: writer)
        let finished = try #require(await writer.finish())
        #expect(released.withLock { $0 }, "finish() must not give up on the OS")
        #expect(finished == url)
        #expect(try await AVURLAsset(url: url).load(.isPlayable))
    }

    /// The test above only sees limits that use the writer's own clock. This keeps any other clock out.
    @Test("No time limit on finishing can hide from the test above")
    func finishHasNoOtherClock() throws {
        let recording = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("SaneVideo/Services/Recording")
        let writer = try String(contentsOf: recording.appendingPathComponent("VideoWriter.swift"), encoding: .utf8)
        #expect(writer.components(separatedBy: "Task.sleep").count == 2, "Only the default clock sleeps")
        for clock in ["imeout", "Dispatch", "asyncAfter", "Timer", "ContinuousClock", "SuspendingClock", "RunLoop", "Date("] {
            #expect(!writer.contains(clock), "\(clock)")
        }
        let engine = try String(contentsOf: recording.appendingPathComponent("RecordingEngine.swift"), encoding: .utf8)
        let start = try #require(engine.range(of: "func stopRecording()"))
        let end = try #require(engine.range(of: "func pauseRecording()"))
        let stop = engine[start.upperBound ..< end.lowerBound]
        #expect(stop.contains("let finalURL = await videoWriter?.finish()\n"), "The engine waits without a limit")
        for clock in ["withTimeout", "sleep", "asyncAfter", "Timer", "Clock"] {
            #expect(!stop.contains(clock), "\(clock)")
        }
    }

    @Test("An unfinished but playable movie is never a successful save")
    func playableFragmentIsNotSuccess() async throws {
        let folder = try TestMedia.makeTempDirectory("PartialFinish")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("partial.mp4")
        // Simulate the callback arriving without the writer transitioning to completed.
        let writer = VideoWriter(targetSize: Self.size, finishWriting: { _, done in done() })
        try writer.start(outputURL: url, targetFrameRate: 30)
        try await write(seconds: 15, withMic: true, to: writer)
        let readable = try await eventually {
            (try? await AVURLAsset(url: url).load(.isPlayable)) == true
        }
        try #require(readable)
        let result = await writer.finish()
        #expect(result == nil)
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test("A failed finish keeps the recording file")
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

    @Test("Failed saves display a warning instead of Recording Complete")
    func failedSaveHidesSuccess() throws {
        let folder = try TestMedia.makeTempDirectory("SaveWarning")
        defer { try? FileManager.default.removeItem(at: folder) }
        let partial = folder.appendingPathComponent("partial.mp4")
        try Data([1, 2, 3]).write(to: partial)
        let app = AppState()
        let presenter = ServiceContainer.shared.errorPresenter
        defer { presenter.clearAll() }
        presenter.present(AppError.recordingEngineError("The camera stopped, so recording ended."))
        for _ in 0 ..< 2 {
            app.presentRecordingResult(nil, attemptedFile: partial)
        }
        #expect(presenter.activeError?.localizedDescription.contains("partial file") == true)
        presenter.dismiss()
        #expect(app.recordingSaveFailed)
        #expect(!app.showQuickAccessOverlay)
        #expect(app.quickAccessRecordingURL == nil)
        #expect(presenter.activeError?.localizedDescription.contains("partial file") == true)
        presenter.dismiss()
        #expect(presenter.activeError?.localizedDescription.contains("camera stopped") == true)
        presenter.dismiss()
        #expect(presenter.activeError == nil)
        #expect(FileManager.default.fileExists(atPath: partial.path))
    }

    @Test("A full critical queue keeps the failed save")
    func fullQueueKeepsSaveWarning() {
        let presenter = ErrorPresenter()
        presenter.present(AppError.recordingSaveIncomplete("partial file"))
        for _ in 0 ..< 10 { presenter.present(AppError.diskSpaceLow) }
        var warnings = 0
        while let error = presenter.activeError {
            if case .recordingSaveIncomplete = error { warnings += 1 }
            presenter.dismiss()
        }
        #expect(warnings == 1)
    }

    @Test("Two low-space reports show one actionable alert")
    func lowSpaceAlert() throws {
        let presenter = ErrorPresenter()
        presenter.present(AppError.diskSpaceLow)
        presenter.present(AppError.diskSpaceLow)
        let alert = try #require(presenter.activeError)
        #expect(alert.recoverySuggestions.contains("Empty the Trash"))
        presenter.dismiss()
        #expect(presenter.activeError == nil)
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
