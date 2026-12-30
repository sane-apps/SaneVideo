import AVFoundation
import Combine
import CoreMedia
import Darwin
import VideoToolbox

@MainActor
class ExportEngine: ExportServiceProtocol {
    // MARK: - Properties

    private let compositor = ExportCompositor()
    private let smartCropService = SmartCropService()
    private let progressTracker = ExportProgressTracker()
    private var exportCancellables = Set<AnyCancellable>()
    private var permanentCancellables = Set<AnyCancellable>()

    private var currentExportTask: Task<URL, Error>?

    final class ExportSessionState: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false

        var isCancelled: Bool { lock.withLock { cancelled } }
        func cancel() { lock.withLock { cancelled = true } }
    }

    private var currentExportState: ExportSessionState?

    private var currentExportStartTime: Date?
    private var currentExportSettings: SaneExportSettings?

    // MARK: - Public State

    private(set) var isExporting = false
    private(set) var progress: Double = 0

    private var isCancelled: Bool {
        currentExportState?.isCancelled ?? false
    }

    // MARK: - Initialization

    init() {}

    // MARK: - Export

    func export(
        project: VideoProject,
        settings: SaneExportSettings,
        outputURL: URL,
        progressHandler: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        guard !isExporting else {
            throw ExportError.alreadyExporting
        }

        guard outputURL.isFileURL,
              !FileManager.default.fileExists(atPath: outputURL.path),
              (try? FileManager.default.destinationOfSymbolicLink(atPath: outputURL.path)) == nil else {
            throw CocoaError(.fileWriteFileExists)
        }

        try validateDiskSpace(for: project, settings: settings, outputURL: outputURL)

        isExporting = true
        let state = ExportSessionState()
        currentExportState = state
        progress = 0
        currentExportStartTime = Date()
        currentExportSettings = settings

        let exportTask = Task {
            try await performAssetWriterExport(
                project: project,
                settings: settings,
                outputURL: outputURL,
                progressHandler: progressHandler
            )
        }

        currentExportTask = exportTask

        do {
            let resultURL = try await ExportActivity.track {
                try await withTaskCancellationHandler {
                    try await exportTask.value
                } onCancel: {
                    state.cancel()
                    exportTask.cancel()
                }
            }
            handleExportCompletion(error: nil)
            progressHandler(1.0)
            return resultURL
        } catch {
            handleExportCompletion(error: error)
            throw error
        }
    }

    // MARK: - AVAssetWriter Implementation

    /// Maps smart-crop keyframes, whose times are in each clip's file, onto the timeline. Every piece that plays
    /// also holds its crop to its own edges: the renderer slides between keyframes, and would pan across a cut.
    nonisolated static func timelineCropKeyframes(
        clips: [VideoClip],
        keyframesByFile: [URL: [CMTime: SuggestedCrop]]
    ) -> [CMTime: SuggestedCrop] {
        var mapped: [CMTime: SuggestedCrop] = [:]
        guard keyframesByFile.values.contains(where: { !$0.isEmpty }) else { return mapped }
        for clip in clips {
            let frames = (keyframesByFile[clip.url] ?? [:]).sorted { $0.key < $1.key }
            func crop(at source: CMTime) -> SuggestedCrop {
                (frames.last { $0.key <= source } ?? frames.first)?.value ?? .default
            }
            let sourceDuration = CMTimeSubtract(min(clip.trimEnd, clip.duration), clip.trimStart)
            for piece in VideoTrackBuilder.computeValidSegments(clip: clip, sourceDuration: sourceDuration) {
                guard let start = clip.timelineSeconds(forSource: piece.start.seconds, forward: true) else { continue }
                func hold(_ crop: SuggestedCrop, at source: CMTime, early: Double = 0) {
                    let seconds = start + (source - piece.start).seconds / clip.speed - early
                    mapped[CMTime(seconds: seconds, preferredTimescale: 600)] = crop
                }
                hold(crop(at: piece.start), at: piece.start)
                for (source, crop) in frames where piece.containsTime(source) { hold(crop, at: source) }
                // A frame right at the cut belongs to the part that was removed.
                let last = frames.last { $0.key < piece.end }?.value ?? crop(at: piece.start)
                hold(last, at: piece.end, early: 1.0 / 600)
            }
        }
        return mapped
    }

    private func performAssetWriterExport(
        project: VideoProject,
        settings: SaneExportSettings,
        outputURL: URL,
        progressHandler: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        AppLogger.export.info(
            "🚀 Starting AVAssetWriter export: \(settings.resolution.displayName) @ \(settings.bitrate / 1_000_000) Mbps"
        )

        // Smart crop runs before building the composition, which needs its keyframes.
        var smartCropKeyframes: [CMTime: SuggestedCrop]?
        if settings.smartCrop.enabled,
           let clips = project.timeline.tracks.first(where: { $0.type == .video && !$0.clips.isEmpty })?.clips {
            AppLogger.export.info("📐 Running smart crop analysis...")
            var keyframesByFile: [URL: [CMTime: SuggestedCrop]] = [:]
            for file in Set(clips.map(\.url)) {
                do {
                    keyframesByFile[file] = try await smartCropService.analyzeVideo(
                        sourceURL: file, settings: settings.smartCrop
                    ).keyframes
                } catch {
                    AppLogger.export.warning("⚠️ Smart crop analysis failed: \(error). Continuing without it for this file.")
                }
            }
            smartCropKeyframes = Self.timelineCropKeyframes(clips: clips, keyframesByFile: keyframesByFile)
            AppLogger.export.info("📐 Smart crop: \(smartCropKeyframes?.count ?? 0) keyframes")
        }

        let compositionResult = try await compositor.createComposition(from: project, settings: settings)
        let composition = compositionResult.composition
        let videoComposition = try await compositor.createVideoComposition(
            for: composition,
            baseVideoComposition: compositionResult.videoComposition,
            settings: settings,
            smartCropKeyframes: smartCropKeyframes
        )
        let reader = try AVAssetReader(asset: composition)

        // Guard against empty video tracks - crashes with "videoTracks count >= 1" assertion
        let videoTracks = composition.tracks(withMediaType: .video)
        guard !videoTracks.isEmpty else {
            throw ExportError.invalidProject("Project has no video clips to export")
        }

        let videoSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Self.readerPixelFormat(for: settings),
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] // Essential for performance
        ]
        let readerVideoOutput = AVAssetReaderVideoCompositionOutput(
            videoTracks: videoTracks,
            videoSettings: videoSettings
        )
        if let vc = videoComposition {
            readerVideoOutput.videoComposition = vc
        }
        readerVideoOutput.alwaysCopiesSampleData = false

        if reader.canAdd(readerVideoOutput) {
            reader.add(readerVideoOutput)
        } else {
            throw ExportError.failedToCreateSession
        }

        var readerAudioOutput: AVAssetReaderAudioMixOutput?
        // The timeline always has sound tracks, even when no clip has sound. Reading only empty ones fails the whole export.
        let audioTracks = composition.tracks(withMediaType: .audio).filter { $0.segments.contains { !$0.isEmpty } }
        if !audioTracks.isEmpty {
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsNonInterleaved: false
            ]
            let audioOutput = AVAssetReaderAudioMixOutput(
                audioTracks: audioTracks,
                audioSettings: audioSettings
            )
            // Volume settings for a track that is not read stop the whole app.
            let readTracks = Set(audioTracks.map(\.trackID))
            let mix = AVMutableAudioMix()
            mix.inputParameters = compositionResult.audioMix.inputParameters.filter { readTracks.contains($0.trackID) }
            audioOutput.audioMix = mix

            if reader.canAdd(audioOutput) {
                reader.add(audioOutput)
                readerAudioOutput = audioOutput
            }
        }

        // Stage on the output volume. Only this newly allocated scratch directory
        // belongs to the export, including after cancellation or writer failure.
        let manager = FileManager.default
        let staging = try manager.url(
            for: .itemReplacementDirectory, in: .userDomainMask,
            appropriateFor: outputURL, create: true
        )
        let tempURL = staging.appendingPathComponent("render").appendingPathExtension(outputURL.pathExtension)
        defer {
            try? manager.removeItem(at: tempURL)
            // Leave an unexpected file in place instead of recursively deleting it.
            staging.withUnsafeFileSystemRepresentation { path in
                if let path { _ = rmdir(path) }
            }
        }

        // Use MOV container for alpha-supporting codecs (HEVC with Alpha, ProRes 4444)
        // MP4 doesn't properly support alpha channels
        let fileType: AVFileType = settings.codec == .hevcWithAlpha ? .mov : .mp4
        let writer = try AVAssetWriter(outputURL: tempURL, fileType: fileType)
        // Move moov atom to start of file for web streaming fast-start
        // Without this, the entire file must download before playback begins
        writer.shouldOptimizeForNetworkUse = true

        var compressionProps: [String: Any] = [
            AVVideoAverageBitRateKey: settings.bitrate,
            AVVideoExpectedSourceFrameRateKey: settings.frameRate,
            // Keyframe interval usually 1x-3x framerate
            AVVideoMaxKeyFrameIntervalKey: Int(settings.frameRate * 2)
        ]

        if let profileLevel = getProfileLevel(for: settings.codec) {
            compressionProps[AVVideoProfileLevelKey] = profileLevel
        }

        let writerVideoSettings: [String: Any] = [
            AVVideoCodecKey: settings.codec,
            AVVideoWidthKey: settings.renderSize.width,
            AVVideoHeightKey: settings.renderSize.height,
            AVVideoCompressionPropertiesKey: compressionProps,
            AVVideoColorPropertiesKey: VideoColor.rec709
        ]

        let writerVideoInput = AVAssetWriterInput(
            mediaType: .video, outputSettings: writerVideoSettings
        )
        writerVideoInput.expectsMediaDataInRealTime = false

        if writer.canAdd(writerVideoInput) {
            writer.add(writerVideoInput)
        }

        var writerAudioInput: AVAssetWriterInput?
        if readerAudioOutput != nil {
            let writerAudioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVNumberOfChannelsKey: 2,
                AVSampleRateKey: 48000,
                AVEncoderBitRateKey: 192_000
            ]
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: writerAudioSettings)
            input.expectsMediaDataInRealTime = false
            if writer.canAdd(input) {
                writer.add(input)
                writerAudioInput = input
            }
        }

        defer {
            if reader.status == .reading { reader.cancelReading() }
            if writer.status == .writing { writer.cancelWriting() }
        }

        guard !Task.isCancelled, !isCancelled else { throw ExportError.cancelled }
        guard reader.startReading() else {
            throw reader.error ?? ExportError.unknown
        }
        guard writer.startWriting() else {
            throw writer.error ?? ExportError.unknown
        }

        writer.startSession(atSourceTime: .zero)

        let processingQueue = DispatchQueue(label: "com.sanevideo.export", qos: .userInitiated)
        let group = DispatchGroup()

        let duration = composition.duration.seconds
        guard duration > 0 else { throw ExportError.unknown }

        // Wrappers for non-Sendable types in @Sendable closures
        struct UncheckedWriter: @unchecked Sendable { let writer: AVAssetWriter }
        struct UncheckedReader: @unchecked Sendable { let reader: AVAssetReader }
        struct UncheckedVideoInput: @unchecked Sendable { let input: AVAssetWriterInput }
        struct UncheckedVideoOutput: @unchecked Sendable { let output: AVAssetReaderVideoCompositionOutput }
        struct UncheckedAudioInput: @unchecked Sendable { let input: AVAssetWriterInput }
        struct UncheckedAudioOutput: @unchecked Sendable { let output: AVAssetReaderAudioMixOutput }

        let uncheckedWriter = UncheckedWriter(writer: writer)
        let uncheckedReader = UncheckedReader(reader: reader)
        let uncheckedVideoInput = UncheckedVideoInput(input: writerVideoInput)
        let uncheckedVideoOutput = UncheckedVideoOutput(output: readerVideoOutput)

        // Thread-safe state for concurrent access
        final class ExportProgressState: @unchecked Sendable {
            private let lock = NSLock()
            private var _lastProgressUpdate = Date()
            private var _exportError: Error?

            var lastProgressUpdate: Date {
                get { lock.withLock { _lastProgressUpdate } }
                set { lock.withLock { _lastProgressUpdate = newValue } }
            }

            var exportError: Error? {
                get { lock.withLock { _exportError } }
                set { lock.withLock { _exportError = newValue } }
            }
        }
        let progressState = ExportProgressState()

        let sessionState = currentExportState
        nonisolated(unsafe) let progressCallback = progressHandler
        nonisolated(unsafe) let publishProgress: @Sendable (Double) -> Void = { [weak self] currentProgress in
            Task { @MainActor [weak self] in
                self?.progress = currentProgress
                progressCallback(currentProgress)
            }
        }

        group.enter()
        writerVideoInput.requestMediaDataWhenReady(on: processingQueue) {
            let videoInput = uncheckedVideoInput.input
            let videoOutput = uncheckedVideoOutput.output

            var shouldContinue = true
            while videoInput.isReadyForMoreMediaData, shouldContinue {
                // Autoreleasepool prevents memory buildup during long exports (8K, 2+ hours)
                autoreleasepool {
                    if sessionState?.isCancelled == true {
                        videoInput.markAsFinished()
                        group.leave()
                        shouldContinue = false
                        return
                    }

                    if let buffer = videoOutput.copyNextSampleBuffer() {
                        if videoInput.append(buffer) {
                            let pts = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
                            let currentProgress = pts / duration

                            // Debounce updates to main thread
                            if Date().timeIntervalSince(progressState.lastProgressUpdate) > 0.1 {
                                progressState.lastProgressUpdate = Date()
                                publishProgress(currentProgress)
                            }
                        } else {
                            progressState.exportError = uncheckedWriter.writer.error ?? ExportError.unknown
                            videoInput.markAsFinished()
                            group.leave()
                            shouldContinue = false
                            return
                        }
                    } else {
                        videoInput.markAsFinished()
                        group.leave()
                        shouldContinue = false
                        return
                    }
                }
            }
        }

        if let writerAudioInput, let readerAudioOutput {
            let uncheckedAudioIn = UncheckedAudioInput(input: writerAudioInput)
            let uncheckedAudioOut = UncheckedAudioOutput(output: readerAudioOutput)

            group.enter()
            writerAudioInput.requestMediaDataWhenReady(on: processingQueue) {
                let audioInput = uncheckedAudioIn.input
                let audioOutput = uncheckedAudioOut.output

                var shouldContinue = true
                while audioInput.isReadyForMoreMediaData, shouldContinue {
                    autoreleasepool {
                        if sessionState?.isCancelled == true {
                            audioInput.markAsFinished()
                            group.leave()
                            shouldContinue = false
                            return
                        }

                        if let buffer = audioOutput.copyNextSampleBuffer() {
                            if !audioInput.append(buffer) {
                                progressState.exportError = uncheckedWriter.writer.error ?? ExportError.unknown
                                audioInput.markAsFinished()
                                group.leave()
                                shouldContinue = false
                                return
                            }
                        } else {
                            audioInput.markAsFinished()
                            group.leave()
                            shouldContinue = false
                            return
                        }
                    }
                }
            }
        }

        // Completion and timeout contend for one result. Cancel the timer when
        // writing finishes so it releases the encoder before the next export.
        final class FinishGate: @unchecked Sendable {
            private let lock = NSLock()
            private var finished = false

            func claim() -> Bool {
                lock.withLock {
                    guard !finished else { return false }
                    finished = true
                    return true
                }
            }
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            group.notify(queue: processingQueue) { @Sendable in
                if sessionState?.isCancelled == true {
                    continuation.resume(throwing: ExportError.cancelled)
                    return
                }
                if let error = progressState.exportError ?? uncheckedReader.reader.error {
                    continuation.resume(throwing: error)
                    return
                }
                guard uncheckedReader.reader.status == .completed else {
                    continuation.resume(throwing: ExportError.unknown)
                    return
                }

                let gate = FinishGate()
                let timer = DispatchSource.makeTimerSource(queue: processingQueue)
                timer.schedule(deadline: .now() + 60)
                timer.setEventHandler { @Sendable in
                    guard gate.claim() else { return }
                    timer.cancel()
                    uncheckedWriter.writer.cancelWriting()
                    continuation.resume(throwing: ExportError.timeout)
                }
                timer.resume()
                uncheckedWriter.writer.finishWriting { @Sendable in
                    guard gate.claim() else { return }
                    timer.cancel()
                    if uncheckedWriter.writer.status == .completed {
                        continuation.resume()
                    } else {
                        continuation.resume(throwing: uncheckedWriter.writer.error ?? ExportError.unknown)
                    }
                }
            }
        }

        guard !Task.isCancelled, !isCancelled else { throw ExportError.cancelled }
        // Output names are chosen to be unused. A late collision must also
        // leave the other file in place. moveItem refuses an occupied path.
        try FileManager.default.moveItem(at: tempURL, to: outputURL)
        return outputURL
    }

    // MARK: - Helpers

    // Opaque HEVC accepts 4:2:0 directly. At 3840 x 2160 this avoids queuing
    // 32 MiB BGRA frames for conversion by the writer. Keep alpha as BGRA.
    static func readerPixelFormat(for settings: SaneExportSettings) -> OSType {
        if settings.resolution == .uhd4K && settings.codec == .hevc {
            return kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        }
        return kCVPixelFormatType_32BGRA
    }

    private func getProfileLevel(for codec: AVVideoCodecType) -> CFString? {
        switch codec {
        case .hevc:
            kVTProfileLevel_HEVC_Main_AutoLevel
        case .hevcWithAlpha:
            // HEVC with Alpha uses Main10 profile for alpha layer support
            kVTProfileLevel_HEVC_Main10_AutoLevel
        case .h264:
            kVTProfileLevel_H264_High_AutoLevel
        default:
            nil
        }
    }

    /// Estimates required space and checks available capacity before export
    private func validateDiskSpace(for project: VideoProject, settings: SaneExportSettings, outputURL: URL) throws {
        let duration = project.timeline.duration.seconds
        guard duration > 0 else { return } // Empty project will fail later anyway

        // Estimate file size: (video bitrate + audio bitrate) * duration / 8 bytes
        let videoBitrate = Double(settings.bitrate)
        let audioBitrate: Double = 128_000 // ~128 kbps for AAC
        let totalBitrate = videoBitrate + audioBitrate

        let estimatedBytes = Int64((totalBitrate * duration) / 8.0)
        // Add 30% overhead for container, metadata, B-frames, etc.
        let requiredSpace = Int64(Double(estimatedBytes) * 1.3)

        let outputVolume = outputURL.deletingLastPathComponent()
        do {
            let values = try outputVolume.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            if let available = values.volumeAvailableCapacityForImportantUsage {
                if available < requiredSpace {
                    AppLogger.export.error("Insufficient disk space. Required: \(requiredSpace) bytes, Available: \(available) bytes")
                    throw ExportError.insufficientDiskSpace(required: requiredSpace, available: available)
                }
                AppLogger.export.info("Disk space check passed. Required: \(requiredSpace) bytes, Available: \(available) bytes")
            }
        } catch let error as ExportError {
            throw error
        } catch {
            // Log but continue if we can't check (better than blocking)
            AppLogger.export.warning("Failed to check disk space: \(error.localizedDescription). Proceeding with export.")
        }
    }

    private func handleExportCompletion(error: Error?) {
        currentExportState = nil
        isExporting = false
        currentExportTask = nil

        if let startTime = currentExportStartTime,
           let settings = currentExportSettings {
            let duration = Date().timeIntervalSince(startTime)
            let operationName = "Export_\(settings.resolution.rawValue)_\(settings.codec.rawValue)"
            let performanceMetrics = ServiceContainer.shared.performanceMetrics

            performanceMetrics.recordOperation(
                name: operationName,
                duration: duration,
                metadata: [
                    "resolution": settings.resolution.rawValue,
                    "codec": settings.codec.rawValue,
                    "bitrate": "\(settings.bitrate)",
                    "method": "AVAssetWriter",
                    "success": error == nil ? "true" : "false"
                ]
            )

            currentExportStartTime = nil
            currentExportSettings = nil
        }

        if let error {
            AppLogger.export.error("❌ Export finished with error: \(error)")
        } else {
            progress = 1.0
            AppLogger.export.info("✅ Export finished successfully")
        }
    }

    func cancelExport() {
        guard isExporting else { return }
        currentExportState?.cancel()
        currentExportTask?.cancel()
        // Completion logic handles the cleanup
    }
}
