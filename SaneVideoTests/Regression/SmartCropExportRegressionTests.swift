// Smart crop export: a disabled crop analysis returns the centered default without
// analyzing frames, and injecting crop keyframes keeps the instruction's
// click/keystroke overlay layers.

import AVFoundation
import CoreMedia
import Foundation
@testable import SaneVideo
import Testing

@Suite("Smart Crop Export Regression Tests")
struct SmartCropExportRegressionTests {
    @Test("Disabled smart crop returns the centered default crop and no keyframes")
    func disabledSmartCropReturnsDefault() async throws {
        let assetURL = TestEnvironment.mockAssetURL
        try #require(FileManager.default.fileExists(atPath: assetURL.path), "Missing fixture \(assetURL.path)")
        var settings = SmartCropSettings()
        settings.enabled = false

        let result = try await SmartCropService().analyzeVideo(sourceURL: assetURL, settings: settings)

        let assetDuration = try await AVURLAsset(url: assetURL).load(.duration)
        #expect(result.keyframes.isEmpty)
        #expect(result.defaultCrop == .default)
        #expect(abs(result.duration.seconds - assetDuration.seconds) < 0.01)
    }

    @Test("Smart crop keyframes from each clip's file land where that clip plays on the timeline")
    func smartCropKeyframesMapToTimeline() throws {
        func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600) }
        let fileA = URL(fileURLWithPath: "/tmp/crop-a.mov")
        let fileB = URL(fileURLWithPath: "/tmp/crop-b.mov")
        // A is trimmed to start 2 s in and plays at 0-8 s; B follows at double speed without its 2-3 s.
        let first = VideoClip(url: fileA, duration: time(10), startTime: .zero, trimStart: time(2))
        var second = VideoClip(url: fileB, duration: time(5), startTime: time(8))
        second.speed = 2
        second.removedRanges = [CodableTimeRange(CMTimeRange(start: time(2), duration: time(1)))]
        let left = SuggestedCrop(centerX: 0.2, centerY: 0.5, scale: 1.0)
        let right = SuggestedCrop(centerX: 0.8, centerY: 0.5, scale: 1.0)

        let mapped = ExportEngine.timelineCropKeyframes(
            clips: [first, second],
            keyframesByFile: [fileA: [time(1): left, time(4): left], fileB: [time(1): right, time(2): left, time(4): right]]
        )

        let bySeconds = mapped.map { (seconds: $0.key.seconds, crop: $0.value) }.sorted { $0.seconds < $1.seconds }
        // Each piece holds its crop to its own edges, so the picture does not slide across a join or a cut.
        let tick = 1.0 / 600
        let expected = [0, 2, 8 - tick, 8, 8.5, 9 - tick, 9, 9.5, 10 - tick]
        try #require(bySeconds.count == expected.count, "\(bySeconds.map(\.seconds))")
        for (found, want) in zip(bySeconds, expected) { #expect(abs(found.seconds - want) < 0.001) }
        #expect(bySeconds.map(\.crop) == [left, left, left, right, right, right, left, right, right])

        // A file with no faces is shown whole, not with its neighbour's framing.
        let plain = ExportEngine.timelineCropKeyframes(clips: [first, second], keyframesByFile: [fileA: [time(4): left]])
        #expect(plain[time(8)] == .default)

        // The first face appears in the part that was cut: the piece before it does not borrow that framing.
        let late = ExportEngine.timelineCropKeyframes(clips: [second], keyframesByFile: [fileB: [time(2): left]])
        #expect(late[time(8)] == .default)
    }

    @Test("Injecting smart crop keyframes keeps interaction overlay layers")
    @MainActor
    func injectSmartCropPreservesInteractionLayers() async throws {
        let interactionLayer = InteractionLayerItem(
            clipID: UUID(),
            timeRange: CMTimeRange(start: .zero, duration: CMTime(seconds: 2, preferredTimescale: 600)),
            clicks: [InteractionClickItem(time: .zero, x: 0.4, y: 0.3, button: 0)],
            cursorPath: [InteractionCursorItem(time: .zero, x: 0.4, y: 0.3, isDown: false)],
            keystrokes: [InteractionKeystrokeItem(id: UUID(), time: .zero, text: "Command + K")],
            style: InteractionOverlayStyle()
        )

        let baseInstruction = SaneVideoCompositionInstruction(
            timeRange: CMTimeRange(start: .zero, duration: CMTime(seconds: 2, preferredTimescale: 600)),
            layerInstructions: [],
            interactionLayers: [interactionLayer]
        )

        let baseVideoComposition = AVMutableVideoComposition()
        baseVideoComposition.instructions = [baseInstruction]

        let keyframes: [CMTime: SuggestedCrop] = [
            .zero: SuggestedCrop(centerX: 0.5, centerY: 0.5, scale: 1.0)
        ]

        let updatedVideoComposition = try await ExportCompositor().createVideoComposition(
            for: AVMutableComposition(),
            baseVideoComposition: baseVideoComposition,
            settings: SaneExportSettings(),
            smartCropKeyframes: keyframes
        )

        let updatedInstruction = try #require(
            updatedVideoComposition?.instructions.first as? SaneVideoCompositionInstruction
        )
        #expect(updatedInstruction.smartCropKeyframes?.count == 1)
        #expect(updatedInstruction.interactionLayers.count == 1)
        #expect(updatedInstruction.interactionLayers.first?.keystrokes.first?.text == "Command + K")
    }
}
