import AVFoundation
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreMedia

private class FrameRateTracker {
    private let targetFPS: Double
    private var frameTimes: [CMTime] = []
    private let windowSize: Int = 60

    init(targetFPS: Double) {
        self.targetFPS = targetFPS
    }

    func recordFrame(at time: CMTime) {
        frameTimes.append(time)
        if frameTimes.count > windowSize {
            frameTimes.removeFirst()
        }
    }

    var currentFPS: Double? {
        guard frameTimes.count >= 2 else { return nil }
        let first = frameTimes.first!
        let last = frameTimes.last!
        let duration = CMTimeSubtract(last, first).seconds
        guard duration > 0 else { return nil }
        return Double(frameTimes.count - 1) / duration
    }
}

@RecordingActor
final class VideoWriter: VideoWriterProtocol {
    private struct UncheckedAssetWriter: @unchecked Sendable {
        let writer: AVAssetWriter
    }

    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var micInput: AVAssetWriterInput?
    private var systemAudioInput: AVAssetWriterInput?
    private var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?

    private let targetSize: CGSize

    private let includesMicrophone: Bool
    private var frameDuration = CMTime(value: 1, timescale: 30)
    private var videoEnd: CMTime = .invalid
    private var sessionStarted = false
    private var sessionStart: CMTime = .zero
    private var finishingTask: Task<URL?, Never>?

    // Use shared CIContext from RenderingService to prevent VFX corruption
    private let ciContext: CIContext

    private let srgbColorSpace = CGColorSpaceCreateDeviceRGB()

    // Drop out-of-order frames: toggling the presenter overlay can send timestamps backwards, and AVAssetWriter then fails with -16364.
    private var lastWrittenVideoTime: CMTime = .invalid
    private var lastWrittenMicTime: CMTime = .invalid
    private var lastWrittenSystemAudioTime: CMTime = .invalid
    private var droppedFrameCount: Int = 0
    private let maxDroppedFramesBeforeWarning = 30  // Log warning if we drop too many

    private var frameRateTracker: FrameRateTracker?
    private var notReadyForDataCount: Int = 0
    private var totalFramesReceived: Int = 0
    private var totalFramesWritten: Int = 0

    private(set) var driftTracker: DriftTracker?

    // PiP Camera Overlay: Latest camera frame for compositing into screen recordings
    private var latestCameraFrame: CVPixelBuffer?
    private let cameraFrameLock = NSLock()

    // PiP Window Frame: Current position and size for accurate compositing
    private var pipWindowFrame: CGRect?
    private var screenFrame: CGRect?
    private var lastFrameUpdateTime: CFTimeInterval = 0
    private let pipFrameLock = NSLock()
    private let frameUpdateInterval: CFTimeInterval = 0.033  // Update every 33ms (30fps for smooth position tracking)

    var isWriting: Bool {
        return assetWriter?.status == .writing
    }

    var error: Error? {
        return assetWriter?.error
    }

    var isReadyForData: Bool {
        // We consider ready if video is ready. Audio tracks buffer independently.
        return videoInput?.isReadyForMoreMediaData == true
    }

    private let finishWriting: @Sendable (AVAssetWriter, @escaping @Sendable () -> Void) -> Void
    /// The writer's only clock, so a test can prove finishing has no time limit without waiting one out.
    private let sleep: @Sendable (Duration) async throws -> Void

    init(
        renderingService: RenderingService = .shared,
        targetSize: CGSize = CGSize(width: 1920, height: 1080),
        includesMicrophone: Bool = true,
        finishWriting: @escaping @Sendable (AVAssetWriter, @escaping @Sendable () -> Void) -> Void = {
            $0.finishWriting(completionHandler: $1)
        },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.ciContext = renderingService.ciContext
        self.targetSize = targetSize
        self.includesMicrophone = includesMicrophone
        self.finishWriting = finishWriting
        self.sleep = sleep
    }

    func start(outputURL: URL, targetFrameRate: Double = 30.0) throws {
        sessionStarted = false
        videoEnd = .invalid
        frameDuration = CMTime(seconds: 1 / max(1, targetFrameRate), preferredTimescale: 60000)
        assetWriter = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        // Optimizing for the network rewrites the whole file at the end, which takes longer the longer the take.
        assetWriter?.shouldOptimizeForNetworkUse = false
        // After a crash or power cut the file still plays up to the last of these.
        assetWriter?.movieFragmentInterval = CMTime(seconds: 10, preferredTimescale: 600)

        // Create format hint with NCLC color space metadata for proper playback
        // Without these tags, videos may appear "washed out" in some players
        var pixelFormatDescription: CMFormatDescription?
        let colorExtensions: [CFString: Any] = [
            // ITU-R BT.709 - Standard for HD video (sRGB compatible)
            kCMFormatDescriptionExtension_ColorPrimaries: kCMFormatDescriptionColorPrimaries_ITU_R_709_2,
            kCMFormatDescriptionExtension_TransferFunction: kCMFormatDescriptionTransferFunction_ITU_R_709_2,
            kCMFormatDescriptionExtension_YCbCrMatrix: kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2
        ]
        CMVideoFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            codecType: kCVPixelFormatType_32BGRA,
            width: Int32(targetSize.width),
            height: Int32(targetSize.height),
            extensions: colorExtensions as CFDictionary,
            formatDescriptionOut: &pixelFormatDescription
        )

        // Add frame rate to video settings to prevent AVAssetWriter from defaulting to low rate
        var videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: targetSize.width,
            AVVideoHeightKey: targetSize.height
        ]

        let averageBitrate: Int
        switch max(targetSize.width, targetSize.height) {
        case 0..<1920:
            averageBitrate = 6_000_000
        case 1920..<3840:
            averageBitrate = 10_000_000
        default:
            averageBitrate = 20_000_000
        }

        var compressionProperties: [String: Any] = [:]
        compressionProperties[AVVideoExpectedSourceFrameRateKey] = targetFrameRate
        compressionProperties[AVVideoAverageBitRateKey] = averageBitrate
        videoSettings[AVVideoCompressionPropertiesKey] = compressionProperties
        // Tag the file as Rec. 709 so players don't guess the color range and show it washed out.
        videoSettings[AVVideoColorPropertiesKey] = VideoColor.rec709

        AppLogger.recording.info(
            "📹 VideoWriter: Configuring for \(targetFrameRate) fps, \(Int(targetSize.width))x\(Int(targetSize.height)) @ \(averageBitrate / 1_000_000) Mbps"
        )

        let vInput = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: videoSettings,
            sourceFormatHint: pixelFormatDescription
        )
        vInput.expectsMediaDataInRealTime = true
        videoInput = vInput

        frameRateTracker = FrameRateTracker(targetFPS: targetFrameRate)
        driftTracker = DriftTracker()

        let sourcePixelBufferAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(targetSize.width),
            kCVPixelBufferHeightKey as String: Int(targetSize.height),
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]

        pixelBufferAdaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: vInput,
            sourcePixelBufferAttributes: sourcePixelBufferAttributes
        )

        // Audio Settings - 48k AAC
        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVNumberOfChannelsKey: 2,
            AVSampleRateKey: 48000,
            AVEncoderBitRateKey: 128_000
        ]

        // Track 1: Microphone
        let mInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        mInput.expectsMediaDataInRealTime = true
        micInput = includesMicrophone ? mInput : nil

        // Track 2: System Audio
        let sInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        sInput.expectsMediaDataInRealTime = true
        systemAudioInput = sInput

        if let writer = assetWriter {
            if writer.canAdd(vInput) { writer.add(vInput) }
            if includesMicrophone, writer.canAdd(mInput) { writer.add(mInput) }
            if writer.canAdd(sInput) { writer.add(sInput) }
            writer.startWriting()
        }
    }

    func startSession(at sourceTime: CMTime) {
        guard let writer = assetWriter, writer.status == .writing else { return }
        writer.startSession(atSourceTime: sourceTime)
        sessionStarted = true
        sessionStart = sourceTime
    }

    /// Update the latest camera frame for PiP overlay during screen recording
    func updateCameraFrame(_ pixelBuffer: CVPixelBuffer?) {
        cameraFrameLock.lock()
        defer { cameraFrameLock.unlock() }
        latestCameraFrame = pixelBuffer
    }

    /// Update the PiP window frame for accurate compositing position
    /// Throttled to avoid updating on every frame
    func updatePiPFrame(_ frame: CGRect?, screenFrame: CGRect?) {
        let now = CACurrentMediaTime()
        pipFrameLock.lock()
        defer { pipFrameLock.unlock() }

        guard now - lastFrameUpdateTime >= frameUpdateInterval else { return }
        lastFrameUpdateTime = now

        if let newFrame = frame, let oldFrame = pipWindowFrame {
            if abs(newFrame.origin.x - oldFrame.origin.x) < 1.0 &&
               abs(newFrame.origin.y - oldFrame.origin.y) < 1.0 &&
               abs(newFrame.width - oldFrame.width) < 1.0 &&
               abs(newFrame.height - oldFrame.height) < 1.0 {
                return  // Frame hasn't changed significantly
            }
        }

        pipWindowFrame = frame
        self.screenFrame = screenFrame
    }

    @discardableResult
    func writeVideo(sampleBuffer: CMSampleBuffer, presentationTime: CMTime, source: RecordingSource = .camera) -> Bool {
        totalFramesReceived += 1

        guard let input = videoInput else {
            AppLogger.recording.warning("⚠️ VideoWriter: videoInput is nil")
            return false
        }

        guard input.isReadyForMoreMediaData else {
            notReadyForDataCount += 1
            if notReadyForDataCount % 30 == 0 {
                AppLogger.recording.warning("⚠️ VideoWriter: input not ready for data (skipped \(notReadyForDataCount) frames so far)")
            }
            return false
        }
        guard let writer = assetWriter, writer.status == .writing else { return false }
        guard let adaptor = pixelBufferAdaptor else {
            AppLogger.recording.error("writeVideo: No pixel buffer adaptor!")
            return false
        }

        // Drop frames whose timestamps go backwards (presenter overlay on macOS 14+); they would trigger error -16364.
        if lastWrittenVideoTime.isValid {
            if presentationTime <= lastWrittenVideoTime {
                droppedFrameCount += 1
                if droppedFrameCount == maxDroppedFramesBeforeWarning {
                    AppLogger.recording.warning("⚠️ VideoWriter: Dropped \(droppedFrameCount) out-of-order frames (timestamp regression detected)")
                }
                return false
            }
        }

        // Start the session if the caller missed it, so the moov atom is written correctly.
        if !sessionStarted {
            startSession(at: presentationTime)
            AppLogger.recording.info("VideoWriter: Auto-started session at \(presentationTime.seconds)")
        }

        return autoreleasepool {
            guard let sourcePixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
                AppLogger.recording.warning("writeVideo: No image buffer in sample")
                return false
            }

            let sourceWidth = CVPixelBufferGetWidth(sourcePixelBuffer)
            let sourceHeight = CVPixelBufferGetHeight(sourcePixelBuffer)

            guard let pool = adaptor.pixelBufferPool else {
                AppLogger.recording.warning("Pixel buffer pool not ready, skipping frame")
                return false
            }

            var destinationPixelBuffer: CVPixelBuffer?
            let status = CVPixelBufferPoolCreatePixelBuffer(nil, pool, &destinationPixelBuffer)

            guard status == kCVReturnSuccess, let destBuffer = destinationPixelBuffer else {
                AppLogger.recording.warning("Failed to create pixel buffer from pool: \(status)")
                return false
            }

            let ciImage = CIImage(cvPixelBuffer: sourcePixelBuffer)

            // Calculate scale to fit target 1080p
            let srcWidth = CGFloat(sourceWidth)
            let srcHeight = CGFloat(sourceHeight)
            let scaleX = targetSize.width / srcWidth
            let scaleY = targetSize.height / srcHeight

            let scaledImage: CIImage
            if abs(scaleX - 1.0) > 0.001 || abs(scaleY - 1.0) > 0.001 {
                scaledImage = ciImage.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
            } else {
                scaledImage = ciImage
            }

            // PiP Overlay: Composite camera feed when recording screen
            var finalImage = scaledImage
            if source == .screen {
                cameraFrameLock.lock()
                let cameraFrame = latestCameraFrame
                cameraFrameLock.unlock()

                pipFrameLock.lock()
                let pipFrame = pipWindowFrame
                let screenFrame = self.screenFrame
                pipFrameLock.unlock()

                if let cameraBuffer = cameraFrame, let pipFrame = pipFrame, let screenFrame = screenFrame {
                    let cameraImage = CIImage(cvPixelBuffer: cameraBuffer)
                    let cameraWidth = CGFloat(CVPixelBufferGetWidth(cameraBuffer))
                    let cameraHeight = CGFloat(CVPixelBufferGetHeight(cameraBuffer))

                    let pipWidth = pipFrame.width
                    let pipHeight = pipFrame.height

                    let scaleX = targetSize.width / screenFrame.width
                    let scaleY = targetSize.height / screenFrame.height

                    let screenRelativeX = pipFrame.origin.x - screenFrame.origin.x
                    let recordingX = screenRelativeX * scaleX

                    // Window frames and Core Image both measure y from the bottom.
                    let recordingY = (pipFrame.origin.y - screenFrame.origin.y) * scaleY

                    let recordingPipWidth = pipWidth * scaleX
                    let recordingPipHeight = pipHeight * scaleY

                    let positionedCamera = bubble(
                        image: cameraImage,
                        sourceSize: CGSize(width: cameraWidth, height: cameraHeight),
                        targetRect: CGRect(
                            x: recordingX,
                            y: recordingY,
                            width: recordingPipWidth,
                            height: recordingPipHeight
                        ),
                        cornerRadius: PresenterOverlayLayout.cornerRadius * scaleX
                    )

                    finalImage = positionedCamera.composited(over: scaledImage)
                } else if let cameraBuffer = cameraFrame {
                    let cameraImage = CIImage(cvPixelBuffer: cameraBuffer)
                    let pipWidth = targetSize.width * 0.2
                    let pipHeight = pipWidth / 1.5
                    let pipX = targetSize.width - pipWidth - 20
                    let positionedCamera = bubble(
                        image: cameraImage,
                        sourceSize: CGSize(
                            width: CGFloat(CVPixelBufferGetWidth(cameraBuffer)),
                            height: CGFloat(CVPixelBufferGetHeight(cameraBuffer))
                        ),
                        targetRect: CGRect(x: pipX, y: 20, width: pipWidth, height: pipHeight),
                        cornerRadius: PresenterOverlayLayout.cornerRadius
                    )
                    finalImage = positionedCamera.composited(over: scaledImage)
                }
            }

            ciContext.render(finalImage, to: destBuffer, bounds: finalImage.extent, colorSpace: srgbColorSpace)

            if writer.status == .writing {
                let success = adaptor.append(destBuffer, withPresentationTime: presentationTime)
                if success {
                    totalFramesWritten += 1
                    lastWrittenVideoTime = presentationTime
                    let duration = CMSampleBufferGetDuration(sampleBuffer)
                    videoEnd = presentationTime + (duration.isNumeric && duration > .zero ? duration : frameDuration)
                    fillSilentAudio(behind: presentationTime)

                    driftTracker?.recordVideoTimestamp(presentationTime)

                    frameRateTracker?.recordFrame(at: presentationTime)
                    if totalFramesWritten % 60 == 0 {  // Log every 60 frames (~2 seconds at 30fps)
                        if let actualFPS = frameRateTracker?.currentFPS {
                            AppLogger.recording.info("📊 VideoWriter: Written \(totalFramesWritten)/\(totalFramesReceived) frames, actual FPS: \(String(format: "%.2f", actualFPS)), dropped: \(droppedFrameCount), notReady: \(notReadyForDataCount)")
                        }
                    }
                    return true
                } else {
                    AppLogger.recording.error("Adaptor append failed: \(writer.error?.localizedDescription ?? "unknown")")
                    return false
                }
            }

            return false
        }
    }

    @discardableResult
    func writeMicAudio(sampleBuffer: CMSampleBuffer) -> Bool {
        guard let input = micInput, input.isReadyForMoreMediaData else { return false }

        // Monotonic timestamp enforcement for audio
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        if lastWrittenMicTime.isValid && pts <= lastWrittenMicTime {
            return false  // Skip out-of-order audio sample
        }

        let appended = append(sampleBuffer, to: input, track: &micTrack)
        if appended {
            lastWrittenMicTime = pts
        }
        return appended
    }

    /// Where a sound track ends so far, invalid until it holds something, and the kind of samples it takes.
    private struct SoundTrack {
        var end: CMTime = .invalid
        var format: CMFormatDescription?
        var samples = 0
    }

    private var micTrack = SoundTrack()
    private var systemTrack = SoundTrack()

    /// The file holds sound back to back, so a missing stretch (a muted microphone, a lost buffer) would pull all later
    /// sound forward, out of step with the picture. Silence takes its place.
    private func append(_ sample: CMSampleBuffer, to input: AVAssetWriterInput, track: inout SoundTrack) -> Bool {
        let start = CMSampleBufferGetPresentationTimeStamp(sample)
        // Silence already stands here: adding this late sound as well would push everything after it back.
        if track.end.isValid, start + CMSampleBufferGetDuration(sample) <= track.end { return false }
        if track.end.isValid, start - track.end > CMTime(value: 5, timescale: 1000) {
            appendSilence(to: input, track: &track, until: start)
        }
        guard input.isReadyForMoreMediaData, input.append(sample) else { return false }
        track.samples += CMSampleBufferGetNumSamples(sample)
        track.end = start + CMSampleBufferGetDuration(sample)
        track.format = CMSampleBufferGetFormatDescription(sample)
        return true
    }

    /// macOS writes the fragments that make a cut-off file playable only once every track has reached them, so a
    /// muted microphone, or a camera take without system sound, would leave the whole file unprotected. Tracks that
    /// fall two seconds behind the picture get silence. At finish, every configured track gets silence through the end.
    private func fillSilentAudio(behind time: CMTime) {
        guard micTrack.end.isValid || systemTrack.end.isValid else { return }
        let limit = CMTime(value: 2, timescale: 1), step = CMTime(value: 1, timescale: 1)
        // The microphone track is only there to fill if the microphone was recording.
        if micTrack.end.isValid, time - micTrack.end > limit, let micInput, micInput.isReadyForMoreMediaData {
            appendSilence(to: micInput, track: &micTrack, until: micTrack.end + step)
        }
        if !systemTrack.end.isValid { systemTrack.end = sessionStart }
        if time - systemTrack.end > limit, let systemAudioInput, systemAudioInput.isReadyForMoreMediaData {
            appendSilence(to: systemAudioInput, track: &systemTrack, until: systemTrack.end + step)
        }
    }

    private func appendSilence(to input: AVAssetWriterInput, track: inout SoundTrack, until end: CMTime) {
        guard let silence = Self.silence(from: track.end, to: end, like: track.format), input.append(silence) else { return }
        AppLogger.recording.info("Silence written for \((end - track.end).seconds) s without sound")
        track.samples += CMSampleBufferGetNumSamples(silence)
        track.end = end
    }

    /// Silence in the format the track already uses, or in the one screen recordings deliver.
    private static func silence(from start: CMTime, to end: CMTime, like format: CMFormatDescription?) -> CMSampleBuffer? {
        var screenSound = AudioStreamBasicDescription(
            mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0
        )
        var format = format
        if format == nil {
            CMAudioFormatDescriptionCreate(
                allocator: nil, asbd: &screenSound, layoutSize: 0, layout: nil,
                magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format
            )
        }
        guard let format, let sound = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              sound.mFormatID == kAudioFormatLinearPCM else { return nil }
        let frames = Int(((end - start).seconds * sound.mSampleRate).rounded())
        let planes = sound.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0 ? 1 : Int(sound.mChannelsPerFrame)
        let bytes = frames * Int(sound.mBytesPerFrame) * planes
        guard frames > 0 else { return nil }
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        )
        guard let block,
              CMBlockBufferFillDataBytes(with: 0, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes) == noErr
        else { return nil }
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: frames,
            presentationTimeStamp: start, packetDescriptions: nil, sampleBufferOut: &sample
        )
        return sample
    }

    /// The camera filled into `targetRect`, cropped to it, with rounded corners like the on-screen bubble.
    private func bubble(image: CIImage, sourceSize: CGSize, targetRect: CGRect, cornerRadius: CGFloat) -> CIImage {
        let filled = aspectFill(image: image, sourceSize: sourceSize, targetRect: targetRect).cropped(to: targetRect)
        let mask = CIFilter.roundedRectangleGenerator()
        mask.extent = targetRect
        mask.radius = Float(cornerRadius)
        mask.color = .white
        let blend = CIFilter.blendWithMask()
        blend.inputImage = filled
        blend.backgroundImage = CIImage.empty()
        blend.maskImage = mask.outputImage
        return blend.outputImage ?? filled
    }

    private func aspectFill(image: CIImage, sourceSize: CGSize, targetRect: CGRect) -> CIImage {
        guard sourceSize.width > 0, sourceSize.height > 0, targetRect.width > 0, targetRect.height > 0 else {
            return image
        }

        let scale = max(targetRect.width / sourceSize.width, targetRect.height / sourceSize.height)
        let scaledSize = CGSize(width: sourceSize.width * scale, height: sourceSize.height * scale)
        let offsetX = targetRect.minX - ((scaledSize.width - targetRect.width) / 2)
        let offsetY = targetRect.minY - ((scaledSize.height - targetRect.height) / 2)

        let scaledImage = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return scaledImage.transformed(by: CGAffineTransform(translationX: offsetX, y: offsetY))
    }

    @discardableResult
    func writeSystemAudio(sampleBuffer: CMSampleBuffer) -> Bool {
        guard let input = systemAudioInput, input.isReadyForMoreMediaData else { return false }

        // Monotonic timestamp enforcement for audio
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        if lastWrittenSystemAudioTime.isValid && pts <= lastWrittenSystemAudioTime {
            return false  // Skip out-of-order audio sample
        }

        let appended = append(sampleBuffer, to: input, track: &systemTrack)
        if appended {
            lastWrittenSystemAudioTime = pts
        }
        return appended
    }

    // finishingTask makes finish() run only once.
    private func getFinishingTask() -> Task<URL?, Never>? {
        return finishingTask
    }

    private func setFinishingTask(_ task: Task<URL?, Never>) {
        finishingTask = task
    }

    func finish() async -> URL? {
        if let existingTask = getFinishingTask() {
            return await existingTask.value
        }

        let task = getOrStartFinishingTask()
        return await task.value
    }

    private func getOrStartFinishingTask() -> Task<URL?, Never> {
        if let existing = finishingTask {
            return existing
        }

        let task = Task {
             return await self.performFinish()
        }
        finishingTask = task
        return task
    }

    // A fragmented movie needs data on each configured input. Interleave one-second
    // buffers so long muted takes neither allocate a take-sized buffer nor stall one encoder.
    private func padAudioTails(until end: CMTime) async -> Bool {
        if micInput != nil, micTrack.samples == 0 { micTrack.end = sessionStart }
        if systemAudioInput != nil, systemTrack.samples == 0 { systemTrack.end = sessionStart }
        // Match silence(from:to:like:) so a fractional sample cannot stall finish.
        func needsPadding(_ track: SoundTrack) -> Bool {
            let rate = track.format.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mSampleRate } ?? 48000
            return ((end - track.end).seconds * rate).rounded() > 0
        }
        let step = CMTime(value: 1, timescale: 1)
        var stalls = 0
        while assetWriter?.status == .writing {
            let needsMic = micInput != nil && needsPadding(micTrack)
            let needsSystem = systemAudioInput != nil && needsPadding(systemTrack)
            if !needsMic && !needsSystem { return true }
            let before = micTrack.samples + systemTrack.samples
            if needsMic, let mic = micInput, mic.isReadyForMoreMediaData {
                appendSilence(to: mic, track: &micTrack, until: min(end, micTrack.end + step))
            }
            if needsSystem, let system = systemAudioInput, system.isReadyForMoreMediaData {
                appendSilence(to: system, track: &systemTrack, until: min(end, systemTrack.end + step))
            }
            if before == micTrack.samples + systemTrack.samples {
                stalls += 1
                guard stalls < 500 else { return false }
                try? await sleep(.milliseconds(10))
            } else {
                stalls = 0
            }
        }
        return false
    }

    private func logFinishFailure(_ writer: AVAssetWriter) {
        let counts = "video \(totalFramesWritten) end \(videoEnd.seconds), mic \(micTrack.samples) end \(micTrack.end.seconds), system \(systemTrack.samples) end \(systemTrack.end.seconds)"
        AppLogger.recording.error("VideoWriter: file not finished, status \(writer.status.rawValue), \(counts)")
        var error = writer.error as NSError?
        var seen = Set<ObjectIdentifier>()
        while let current = error, seen.insert(ObjectIdentifier(current)).inserted {
            let detail = "\(current.domain) code \(current.code) userInfo \(current.userInfo)"
            AppLogger.recording.error("VideoWriter: \(detail)")
            error = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
    }

    /// Waits for as long as macOS needs. A file that holds frames is never deleted: if finishing fails, what
    /// was written up to the last fragment still plays.
    private func performFinish() async -> URL? {
        defer { cleanup() }
        guard let writer = assetWriter else { return nil }
        let outputURL = writer.outputURL

        guard sessionStarted else {
            AppLogger.recording.warning("VideoWriter: Session never started, cancelling")
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: outputURL)
            return nil
        }

        if writer.status == .writing {
            // The engine has stopped accepting samples. End at the last accepted sample's
            // trailing edge, including its duration, even when audio arrived last.
            let ends = [videoEnd, micTrack.end, systemTrack.end].filter { $0.isNumeric }
            if let end = ends.max(), end > sessionStart {
                if !(await padAudioTails(until: end)) {
                    // Still let AVFoundation finalize the video if a sound encoder stalled.
                    AppLogger.recording.error("VideoWriter: could not finish padding silent inputs")
                    guard writer.status == .writing else {
                        logFinishFailure(writer)
                        return nil
                    }
                }
                writer.endSession(atSourceTime: end)
            }
            videoInput?.markAsFinished()
            micInput?.markAsFinished()
            systemAudioInput?.markAsFinished()
            let uncheckedWriter = UncheckedAssetWriter(writer: writer)
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                finishWriting(uncheckedWriter.writer) { done.resume() }
            }
        }
        if writer.status == .completed, writer.error == nil {
            AppLogger.recording.info("VideoWriter: Successfully finished writing")
            return outputURL
        }

        logFinishFailure(writer)
        // A readable fragment may be missing the tail. Leave it on disk for recovery,
        // but never pass it to the Recording Complete flow.
        return nil
    }

    private func cleanup() {
        assetWriter = nil
        videoInput = nil
        micInput = nil
        systemAudioInput = nil
        pixelBufferAdaptor = nil
        sessionStarted = false

        lastWrittenVideoTime = .invalid
        lastWrittenMicTime = .invalid
        lastWrittenSystemAudioTime = .invalid
        micTrack = SoundTrack()
        systemTrack = SoundTrack()

        if droppedFrameCount > 0 {
            AppLogger.recording.info("VideoWriter: Total dropped frames due to timestamp regression: \(droppedFrameCount)")
        }
        if notReadyForDataCount > 0 {
            AppLogger.recording.info("VideoWriter: Total frames skipped (input not ready): \(notReadyForDataCount)")
        }
        if let finalFPS = frameRateTracker?.currentFPS {
            AppLogger.recording.info("VideoWriter: Final statistics - Written: \(totalFramesWritten)/\(totalFramesReceived), Final FPS: \(String(format: "%.2f", finalFPS)), Dropped: \(droppedFrameCount), NotReady: \(notReadyForDataCount)")
        }

        droppedFrameCount = 0
        notReadyForDataCount = 0
        totalFramesReceived = 0
        totalFramesWritten = 0
        frameRateTracker = nil
        driftTracker?.reset()
        driftTracker = nil

        // Clear the latest camera frame to free high-resolution pixel buffer
        cameraFrameLock.lock()
        latestCameraFrame = nil
        cameraFrameLock.unlock()
    }
}

/// Encoder color tags. Untagged H.264/HEVC makes players guess the range and look washed out.
enum VideoColor {
    static var rec709: [String: Any] {
        [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
        ]
    }
}
