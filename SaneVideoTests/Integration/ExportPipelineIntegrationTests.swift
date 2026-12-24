// Core export pipeline integration tests: basic exports, resolution, codecs.
// Additional tests split into:
// - ExportAudioIntegrationTests.swift
// - ExportEffectsIntegrationTests.swift
// - ExportEdgeCaseIntegrationTests.swift

import AVFoundation
import Metal
import CoreMedia
import XCTest

@testable import SaneVideo

/// Core integration tests for the export pipeline.
final class ExportPipelineIntegrationTests: XCTestCase {

    // MARK: - Properties

    var projectState: ProjectState!
    var exportEngine: ExportEngine!
    var tempOutputURL: URL!
    var testAssetURL: URL!

    // MARK: - Setup & Teardown

    @MainActor
    override func setUp() {
        super.setUp()
        projectState = ProjectState()
        exportEngine = ExportEngine()

        let tempDir = FileManager.default.temporaryDirectory
        tempOutputURL = tempDir.appendingPathComponent("test_export_\(UUID().uuidString).mp4")
        testAssetURL = getTestAssetURL()
    }

    override func tearDown() {
        if let url = tempOutputURL, FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
        projectState = nil
        exportEngine = nil
        super.tearDown()
    }

    // MARK: - Helper Methods

    private func getTestAssetURL() -> URL {
        let silenceAsset = TestEnvironment.testAsset(named: "test_silence.mp4")
        if FileManager.default.fileExists(atPath: silenceAsset.path) {
            return silenceAsset
        }
        return TestEnvironment.mockAssetURL
    }

    @MainActor
    private func createProjectWithClip() async throws -> (VideoProject, VideoClip) {
        let asset = AVURLAsset(url: testAssetURL)
        let duration = try await asset.load(.duration)

        let clip = VideoClip(
            url: testAssetURL,
            duration: duration,
            startTime: .zero
        )

        projectState.startNewProject()
        projectState.addTrack(type: .video, name: "Video Track 1")
        projectState.addClip(clip)

        guard let project = projectState.currentProject else {
            throw TestError.projectNotCreated
        }

        return (project, clip)
    }

    private func verifyExportedFile(at url: URL) async throws -> AVAsset {
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "Exported file should exist")

        let fileSize = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? 0
        XCTAssertGreaterThan(fileSize, 0, "Exported file should not be empty")

        let asset = AVURLAsset(url: url)
        let isPlayable = try await asset.load(.isPlayable)
        XCTAssertTrue(isPlayable, "Exported file should be playable")

        return asset
    }

    private func getVideoDimensions(from asset: AVAsset) async throws -> CGSize {
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard let track = tracks.first else {
            throw TestError.noVideoTrack
        }
        let size = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)

        let transformedSize = size.applying(transform)
        return CGSize(width: abs(transformedSize.width), height: abs(transformedSize.height))
    }

    // MARK: - Basic Export Tests

    @MainActor
    func testBasicExportProducesPlayableFile() async throws {
        guard FileManager.default.fileExists(atPath: testAssetURL.path) else {
            throw XCTSkip("Test asset not available at \(testAssetURL.path)")
        }

        // The default is 4K. Hosted CI Macs have a virtual GPU that runs out of memory at 4K,
        // so every other export test renders 1080p.
        if MTLCreateSystemDefaultDevice()?.name.contains("Paravirtual") == true {
            throw XCTSkip("4K export needs a real GPU; this Mac has a virtual one")
        }
        let (project, _) = try await createProjectWithClip()
        let settings = SaneExportSettings()

        var lastProgress: Double = 0
        let outputURL = try await exportEngine.export(
            project: project,
            settings: settings,
            outputURL: tempOutputURL
        ) { progress in
            lastProgress = progress
        }

        let exportedAsset = try await verifyExportedFile(at: outputURL)

        let dimensions = try await getVideoDimensions(from: exportedAsset)
        XCTAssertEqual(dimensions, settings.renderSize)
        let tracks = try await exportedAsset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let rate = try await track.load(.nominalFrameRate)
        XCTAssertEqual(rate, settings.frameRate, accuracy: 0.5)
        if testAssetURL.lastPathComponent == "test_silence.mp4" {
            try await checkColorBars(in: exportedAsset)
        }
        let exportedDuration = try await exportedAsset.load(.duration)
        let originalAsset = AVURLAsset(url: testAssetURL)
        let originalDuration = try await originalAsset.load(.duration)

        XCTAssertEqual(
            exportedDuration.seconds,
            originalDuration.seconds,
            accuracy: 0.5,
            "Exported duration should match original"
        )

        XCTAssertEqual(lastProgress, 1.0, accuracy: 0.01, "Progress should reach 100%")
    }

    @MainActor
    func testOnlyOpaque4KHEVCUsesBiPlanarFrames() {
        var settings = SaneExportSettings()
        XCTAssertEqual(ExportEngine.readerPixelFormat(for: settings), kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        settings.aspectRatio = .vertical9x16
        XCTAssertEqual(ExportEngine.readerPixelFormat(for: settings), kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        for codec in [AVVideoCodecType.hevcWithAlpha, .h264] {
            settings.codec = codec
            XCTAssertEqual(ExportEngine.readerPixelFormat(for: settings), kCVPixelFormatType_32BGRA)
        }
        settings.codec = .hevc
        settings.resolution = .hd1080
        XCTAssertEqual(ExportEngine.readerPixelFormat(for: settings), kCVPixelFormatType_32BGRA)
    }

    // The bundled synthetic clip has saturated red, green and blue patches.
    // Decode a real output frame so an empty or grayscale 4K movie cannot pass.
    private func checkColorBars(in asset: AVAsset) async throws {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.maximumSize = CGSize(width: 64, height: 36)
        let (frame, _) = try await generator.image(at: CMTime(seconds: 0.5, preferredTimescale: 600))
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 64, height: 36, bitsPerComponent: 8, bytesPerRow: 64 * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ))
        context.draw(frame, in: CGRect(x: 0, y: 0, width: 64, height: 36))
        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        for channel in 0 ..< 3 {
            let matches = stride(from: 0, to: 64 * 36 * 4, by: 4).filter { index in
                pixels[index + channel] > 170
                    && pixels[index + (channel + 1) % 3] < 80
                    && pixels[index + (channel + 2) % 3] < 80
            }
            XCTAssertGreaterThan(matches.count, 20, "Missing a primary color in the exported test chart")
        }
    }

    // MARK: - Resolution Tests

    /// Exports to a fresh temp file and deletes it when the test ends.
    @MainActor
    private func export(_ project: VideoProject, settings: SaneExportSettings) async throws -> (AVAsset, URL) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("pipeline_\(UUID().uuidString).mp4")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let outputURL = try await exportEngine.export(
            project: project,
            settings: settings,
            outputURL: url
        ) { _ in }
        return (try await verifyExportedFile(at: outputURL), outputURL)
    }

    @MainActor
    func testExportMatchesRequestedResolution() async throws {
        guard FileManager.default.fileExists(atPath: testAssetURL.path) else {
            throw XCTSkip("Test asset not available")
        }

        let (project, _) = try await createProjectWithClip()
        let cases: [SaneExportSettings.ExportResolution] = [.hd1080, .hd720]

        for resolution in cases {
            var settings = SaneExportSettings()
            settings.resolution = resolution
            let (exportedAsset, _) = try await export(project, settings: settings)
            let dimensions = try await getVideoDimensions(from: exportedAsset)

            let expected = resolution.size
            let matchesLandscape = abs(dimensions.width - expected.width) < 2
                && abs(dimensions.height - expected.height) < 2
            let matchesPortrait = abs(dimensions.width - expected.height) < 2
                && abs(dimensions.height - expected.width) < 2

            XCTAssertTrue(
                matchesLandscape || matchesPortrait,
                "Expected \(resolution.rawValue), got \(dimensions.width)x\(dimensions.height)"
            )
        }
    }

    // MARK: - Codec Tests

    @MainActor
    func testExportUsesRequestedCodec() async throws {
        guard FileManager.default.fileExists(atPath: testAssetURL.path) else {
            throw XCTSkip("Test asset not available")
        }

        let (project, _) = try await createProjectWithClip()
        let cases: [(AVVideoCodecType, CMVideoCodecType)] = [
            (.h264, kCMVideoCodecType_H264),
            (.hevc, kCMVideoCodecType_HEVC)
        ]

        for (codec, expectedSubtype) in cases {
            var settings = SaneExportSettings()
            settings.codec = codec
            settings.resolution = .hd1080
            let (exportedAsset, _) = try await export(project, settings: settings)

            guard let track = try await exportedAsset.loadTracks(withMediaType: .video).first,
                  let format = try await track.load(.formatDescriptions).first else {
                throw TestError.noVideoTrack
            }
            XCTAssertEqual(
                CMFormatDescriptionGetMediaSubType(format),
                expectedSubtype,
                "Export with \(codec.rawValue) wrote the wrong codec"
            )
        }
    }

    // MARK: - Helper Types

    enum TestError: Error {
        case projectNotCreated
        case noVideoTrack
        case exportFailed
    }
}
