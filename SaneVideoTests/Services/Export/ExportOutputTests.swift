// Export file naming (ExportDestination) and native GIF export (GIFExporter), in temp folders only.

import AppKit
import AVFoundation
import CoreMedia
import Foundation
import ImageIO
@testable import SaneVideo
import SwiftUI
import Testing

@Suite("Export Destination")
struct ExportDestinationTests {
    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ second: Int) throws -> Date {
        let components = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
        return try #require(Calendar.current.date(from: components))
    }

    @Test("Timestamp reads yyyy-MM-dd at HH.mm.ss on a 24-hour clock, zero-padded")
    func timestampFormat() throws {
        #expect(try ExportDestination.timestamp(date(2026, 10, 16, 21, 46, 57)) == "2026-10-16 at 21.46.57")
        #expect(try ExportDestination.timestamp(date(2026, 1, 5, 9, 3, 7)) == "2026-01-05 at 09.03.07")
        #expect(try ExportDestination.timestamp(date(2026, 1, 5, 0, 0, 0)) == "2026-01-05 at 00.00.00")
    }

    @Test("File name is project name, optional suffix, then timestamp")
    func fileNaming() throws {
        let folder = try TestMedia.makeTempDirectory("ExportDestination")
        defer { try? FileManager.default.removeItem(at: folder) }
        let when = try date(2026, 10, 16, 21, 46, 57)

        let movie = ExportDestination.url(for: "Project", ext: "mp4", in: folder, date: when)
        let transcript = ExportDestination.url(for: "Project", suffix: "Transcript", ext: "pdf", in: folder, date: when)
        let unsafe = ExportDestination.url(for: "A/B:C", ext: "gif", in: folder, date: when)

        #expect(movie.lastPathComponent == "Project 2026-10-16 at 21.46.57.mp4")
        #expect(movie.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL)
        #expect(transcript.lastPathComponent == "Project Transcript 2026-10-16 at 21.46.57.pdf")
        #expect(unsafe.lastPathComponent == "A-B-C 2026-10-16 at 21.46.57.gif")
    }

    @Test("A taken name gets \" 2\", then \" 3\"")
    func uniqueNames() throws {
        let folder = try TestMedia.makeTempDirectory("ExportDestination")
        defer { try? FileManager.default.removeItem(at: folder) }
        let when = try date(2026, 10, 16, 21, 46, 57)

        let first = ExportDestination.url(for: "Project", ext: "mp4", in: folder, date: when)
        FileManager.default.createFile(atPath: first.path, contents: Data())
        let second = ExportDestination.url(for: "Project", ext: "mp4", in: folder, date: when)
        FileManager.default.createFile(atPath: second.path, contents: Data())
        let third = ExportDestination.url(for: "Project", ext: "mp4", in: folder, date: when)

        #expect(second.lastPathComponent == "Project 2026-10-16 at 21.46.57 2.mp4")
        #expect(third.lastPathComponent == "Project 2026-10-16 at 21.46.57 3.mp4")
    }
}

@Suite("Export without sound")
struct SilentExportTests {
    @Test("A recording made without a microphone still exports")
    @MainActor
    func clipWithoutSoundExports() async throws {
        let folder = try TestMedia.makeTempDirectory("SilentExport")
        defer { try? FileManager.default.removeItem(at: folder) }
        let video = folder.appendingPathComponent("silent.mp4")
        try await TestMedia.writeVideo(to: video, width: 320, height: 240, fps: 30, frameCount: 60)

        var project = VideoProject(name: "Silent")
        let clip = VideoClip(url: video, duration: CMTime(value: 60, timescale: 30))
        project.updateTimeline(Timeline(tracks: [Track(name: "Main Video", type: .video, clips: [clip], zIndex: 0)]))

        let exported = try await ExportEngine().export(
            project: project,
            settings: SaneExportSettings(codec: .h264, resolution: .hd720, bitrate: 2_000_000, frameRate: 30),
            outputURL: folder.appendingPathComponent("out.mp4")
        ) { _ in }

        let duration = try await AVURLAsset(url: exported).load(.duration).seconds
        #expect(abs(duration - 2) < 0.1)
    }

    @Test("Silent clips beside clips with sound: the export keeps every sound and its volume")
    @MainActor
    func mixedClipsKeepTheirSound() async throws {
        let folder = try TestMedia.makeTempDirectory("MixedExport")
        defer { try? FileManager.default.removeItem(at: folder) }
        let video = folder.appendingPathComponent("silent.mp4")
        let tone = folder.appendingPathComponent("tone.wav")
        try await TestMedia.writeVideo(to: video, width: 320, height: 240, fps: 30, frameCount: 120)
        try TestMedia.writeToneAndSilence([(true, 1)], to: tone)

        func clip(_ url: URL, at start: Double, seconds: Double, volume: Float = 1) -> VideoClip {
            var clip = VideoClip(url: url, duration: CMTime(seconds: seconds, preferredTimescale: 600))
            clip.startTime = CMTime(seconds: start, preferredTimescale: 600)
            clip.volume = volume
            return clip
        }
        // Sound in seconds 1 to 2 at full volume, and 3 to 4 at half; a track whose only clip has no sound, too.
        var project = VideoProject(name: "Mixed")
        project.updateTimeline(Timeline(tracks: [
            Track(name: "Main Video", type: .video, clips: [clip(video, at: 0, seconds: 4)], zIndex: 0),
            Track(name: "Music", type: .audio, clips: [clip(tone, at: 1, seconds: 1), clip(tone, at: 3, seconds: 1, volume: 0.5)], zIndex: 1),
            Track(name: "Empty", type: .audio, clips: [clip(video, at: 0, seconds: 4)], zIndex: 2)
        ]))
        let exported = try await ExportEngine().export(
            project: project,
            settings: SaneExportSettings(codec: .h264, resolution: .hd720, bitrate: 2_000_000, frameRate: 30),
            outputURL: folder.appendingPathComponent("out.mp4")
        ) { _ in }

        // Loudness of the middle of each second.
        let asset = AVURLAsset(url: exported)
        let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1
        ])
        reader.add(output)
        reader.startReading()
        var samples: [Int16] = []
        while let buffer = output.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(buffer) {
            let start = samples.count
            samples.append(contentsOf: repeatElement(0, count: CMBlockBufferGetDataLength(block) / 2))
            _ = samples.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: CMBlockBufferGetDataLength(block), destination: $0.baseAddress! + start * 2)
            }
        }
        func loudness(second: Int) -> Double {
            let part = samples[(second * 48000 + 12000) ..< (second * 48000 + 36000)]
            return (part.reduce(0.0) { $0 + pow(Double($1) / 32768, 2) } / Double(part.count)).squareRoot()
        }
        try #require(samples.count > 4 * 48000 - 4800)
        let levels = (0 ..< 4).map { loudness(second: $0) }
        #expect(levels[0] < 0.01 && levels[2] < 0.01, "\(levels)")
        #expect(levels[1] > 0.25, "\(levels)")
        #expect(abs(levels[3] / levels[1] - 0.5) < 0.1, "\(levels)")
    }
}

@Suite("Exported picture")
@MainActor
struct ExportedPictureTests {
    /// Exports half a second of one plain color through the real exporter and returns a frame of the result.
    private func exportedFrame(
        of color: SIMD3<Double>, style: CaptionStyle? = nil, background: BackgroundEffect? = nil
    ) async throws -> NSBitmapImageRep {
        let folder = try TestMedia.makeTempDirectory("ExportedPicture")
        defer { try? FileManager.default.removeItem(at: folder) }
        let video = folder.appendingPathComponent("plain.mp4")
        try await TestMedia.writeVideo(to: video, width: 1280, height: 720, fps: 30, frameCount: 15, color: color)

        let duration = CMTime(value: 15, timescale: 30)
        var clip = VideoClip(url: video, duration: duration)
        clip.backgroundEffect = background
        if style != nil { clip.captions = [Caption(text: "Here is the take.", startTime: .zero, endTime: duration)] }
        var project = VideoProject(name: "Plain")
        if let style { project.captionStyle = style }
        project.updateTimeline(Timeline(tracks: [Track(name: "Main Video", type: .video, clips: [clip], zIndex: 0)]))

        let exported = try await ExportEngine().export(
            project: project,
            settings: SaneExportSettings(codec: .h264, resolution: .hd720, bitrate: 8_000_000, frameRate: 30),
            outputURL: folder.appendingPathComponent("out.mp4")
        ) { _ in }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: exported))
        return NSBitmapImageRep(cgImage: try await generator.image(at: CMTime(value: 6, timescale: 30)).image)
    }

    private func color(_ picture: NSBitmapImageRep, x: Int, y: Int) throws -> SIMD3<Double> {
        let color = try #require(picture.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
        return SIMD3(Double(color.redComponent), Double(color.greenComponent), Double(color.blueComponent))
    }

    @Test(
        "Caption styles with a box show it in the exported video, where the editor draws it",
        arguments: [CaptionStyle.modern, .instagram, .snapchat, .youtube]
    )
    func captionBoxIsExported(style: CaptionStyle) async throws {
        let size = CGSize(width: 1280, height: 720)
        let caption = Caption(text: "Here is the take.", startTime: .zero, endTime: CMTime(value: 1, timescale: 1))
        let renderer = ImageRenderer(content:
            CaptionOverlayView(caption: caption, currentTime: .zero, style: style)
                .frame(width: size.width, height: size.height)
                .background(Color.white))
        renderer.scale = 1
        let editor = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        let export = try await exportedFrame(of: SIMD3(1, 1, 1), style: style)

        // Darkened pixels on the line through the middle of the box, and down its left padding.
        func box(_ picture: NSBitmapImageRep) throws -> CGRect {
            let middle = Int(size.height * 0.875)
            let columns = try (0 ..< Int(size.width)).filter { try color(picture, x: $0, y: middle).x < 0.8 }
            let left = try #require(columns.first, "no box"), right = try #require(columns.last)
            let rows = try (0 ..< Int(size.height)).filter { try color(picture, x: left + 5, y: $0).x < 0.8 }
            let top = try #require(rows.first), bottom = try #require(rows.last)
            return CGRect(x: left, y: top, width: right - left, height: bottom - top)
        }
        let shown = try box(editor), exported = try box(export)
        #expect(shown.width > 200 && shown.width < 700 && shown.height > 40, "editor box \(shown)")
        #expect(abs(shown.minX - exported.minX) < 12 && abs(shown.maxX - exported.maxX) < 12, "\(shown) vs \(exported)")
        #expect(abs(shown.minY - exported.minY) < 10 && abs(shown.maxY - exported.maxY) < 10, "\(shown) vs \(exported)")

        // White behind a black box: what is left is the box's transparency.
        let boxHex = try #require(style.boxColor)
        let opacity = Double(try #require(NSColor(hex: boxHex)).alphaComponent)
        let inside = try color(export, x: Int(exported.minX) + 5, y: Int(exported.midY))
        #expect(abs(inside.x - (1 - opacity)) < 0.08, "box is \(inside), should let \(1 - opacity) through")
    }

    @Test(
        "Chroma removes the key color and nothing else",
        arguments: [
            (SIMD3(0.0, 1.0, 0.0), BackgroundEffect.greenScreen, true),
            (SIMD3(0.0, 0.694, 0.251), .greenScreen, true),
            (SIMD3(0.05, 0.45, 0.17), .greenScreen, true),
            (SIMD3(0.86, 0.67, 0.57), .greenScreen, false),
            (SIMD3(0.36, 0.24, 0.18), .greenScreen, false),
            // A key color saved in a project from before green was offered.
            (SIMD3(0.22, 0.45, 1.0), .chromaKey(red: 0.22, green: 0.45, blue: 1, sensitivity: 0.2), true)
        ]
    )
    func chromaRemovesTheKeyColor(shown: SIMD3<Double>, effect: BackgroundEffect, removed: Bool) async throws {
        let middle = try color(try await exportedFrame(of: shown, background: effect), x: 640, y: 360)
        let expected = removed ? SIMD3(0.0, 0.0, 0.0) : shown
        for channel in 0 ..< 3 {
            #expect(abs(middle[channel] - expected[channel]) < 0.08, "\(shown) came out as \(middle)")
        }
    }
}

@Suite("GIF Exporter")
struct GIFExporterTests {
    private struct GIFInfo {
        let frameCount: Int
        let width: Int
        let height: Int
        let loopCount: Int?
        let firstDelay: Double?
    }

    private func readGIF(_ url: URL) throws -> GIFInfo {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let fileProperties = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
        let fileGIF = fileProperties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let frame = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let frameGIF = frame[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        return try GIFInfo(
            frameCount: CGImageSourceGetCount(source),
            width: #require(frame[kCGImagePropertyPixelWidth] as? Int),
            height: #require(frame[kCGImagePropertyPixelHeight] as? Int),
            loopCount: fileGIF?[kCGImagePropertyGIFLoopCount] as? Int,
            firstDelay: frameGIF?[kCGImagePropertyGIFDelayTime] as? Double
        )
    }

    @Test("Exports fps x duration frames at the requested width, looping forever")
    func exportsExpectedFrames() async throws {
        let folder = try TestMedia.makeTempDirectory("GIFExporter")
        defer { try? FileManager.default.removeItem(at: folder) }
        let video = folder.appendingPathComponent("source.mp4")
        try await TestMedia.writeVideo(to: video, width: 320, height: 240, fps: 30, frameCount: 60)
        let gif = folder.appendingPathComponent("out.gif")

        try await GIFExporter.export(inputURL: video, outputURL: gif, fps: 10, width: 160, startTime: 0.5, duration: 1.0)

        let info = try readGIF(gif)
        #expect(info.frameCount == 10)
        #expect(info.width == 160)
        #expect(info.height == 120)
        #expect(info.loopCount == 0)
        #expect(abs((info.firstDelay ?? 0) - 0.1) < 0.011)
    }

    @Test("A duration longer than the clip is clamped to what is left of the clip")
    func clampsDurationToClip() async throws {
        let folder = try TestMedia.makeTempDirectory("GIFExporter")
        defer { try? FileManager.default.removeItem(at: folder) }
        let video = folder.appendingPathComponent("source.mp4")
        try await TestMedia.writeVideo(to: video, width: 320, height: 240, fps: 30, frameCount: 60)
        let gif = folder.appendingPathComponent("long.gif")

        try await GIFExporter.export(inputURL: video, outputURL: gif, fps: 5, width: 160, startTime: 0, duration: 10)

        let clipSeconds = try await AVURLAsset(url: video).load(.duration).seconds
        let frames = try readGIF(gif).frameCount
        #expect(frames == Int(clipSeconds * 5))
        #expect(frames < 50, "10 s at 5 fps would be 50 frames; the 2 s clip allows about 10")
    }

    @Test("A GIF of the edited timeline leaves out what Clean Up cut")
    @MainActor
    func skipsCutRanges() async throws {
        let folder = try TestMedia.makeTempDirectory("GIFExporter")
        defer { try? FileManager.default.removeItem(at: folder) }
        let video = folder.appendingPathComponent("source.mp4")
        try await TestMedia.writeVideo(to: video, width: 320, height: 240, fps: 30, frameCount: 60)
        let clipDuration = try await AVURLAsset(url: video).load(.duration)
        var clip = VideoClip(url: video, duration: clipDuration)
        clip.removedRanges = [CodableTimeRange(CMTimeRange(
            start: CMTime(seconds: 0.5, preferredTimescale: 600),
            duration: CMTime(seconds: 1.0, preferredTimescale: 600)
        ))]
        var project = VideoProject(name: "GIF Cut")
        project.updateTimeline(Timeline(tracks: [Track(name: "Video 1", type: .video, clips: [clip], zIndex: 0)]))
        let built = try await CompositionBuilder.build(from: project)
        let gif = folder.appendingPathComponent("cut.gif")

        try await GIFExporter.export(
            source: .init(asset: built.composition, videoComposition: built.videoComposition),
            outputURL: gif, fps: 10, width: 160, startTime: 0, duration: 10
        )

        let frames = try readGIF(gif).frameCount
        #expect(frames == Int((clipDuration.seconds - 1.0) * 10), "the 1 s cut must not be in the GIF")
    }

    @Test("The Export window's GIF is the edited timeline: every clip, at its speed")
    @MainActor
    func projectGIFFollowsTimeline() async throws {
        let folder = try TestMedia.makeTempDirectory("GIFProject")
        defer { try? FileManager.default.removeItem(at: folder) }
        func clip(_ name: String, _ color: SIMD3<Double>, speed: Double) async throws -> VideoClip {
            let video = folder.appendingPathComponent(name)
            try await TestMedia.writeVideo(to: video, width: 320, height: 240, fps: 30, frameCount: 60, color: color)
            var clip = VideoClip(url: video, duration: try await AVURLAsset(url: video).load(.duration))
            clip.speed = speed
            return clip
        }
        let red = try await clip("red.mp4", [1, 0, 0], speed: 2)
        var blue = try await clip("blue.mp4", [0, 0, 1], speed: 1)
        blue.startTime = red.effectiveDuration
        var project = VideoProject(name: "Two clips")
        project.updateTimeline(Timeline(tracks: [Track(name: "Video 1", type: .video, clips: [red, blue], zIndex: 0)]))
        let gif = folder.appendingPathComponent("project.gif")

        try await GIFExporter.export(project: project, outputURL: gif)

        let source = try #require(CGImageSourceCreateWithURL(gif as CFURL, nil))
        let count = CGImageSourceGetCount(source)
        #expect(abs(count - 30) <= 1, "1 s of red at double speed, then 2 s of blue, at 10 fps: \(count)")
        let last = try #require(CGImageSourceCreateImageAtIndex(source, count - 1, nil))
        let color = try #require(NSBitmapImageRep(cgImage: last).colorAt(x: last.width / 2, y: last.height / 2)?
            .usingColorSpace(.sRGB))
        #expect(color.blueComponent > 0.6 && color.redComponent < 0.4, "The GIF ends on the second clip")
    }

    @Test("The Export window's GIF uses the selected output shape")
    @MainActor
    func projectGIFUsesSelectedAspectRatio() async throws {
        let folder = try TestMedia.makeTempDirectory("GIFAspectRatio")
        defer { try? FileManager.default.removeItem(at: folder) }
        let video = folder.appendingPathComponent("source.mp4")
        try await TestMedia.writeVideo(to: video, width: 320, height: 240, fps: 30, frameCount: 30)
        let clip = VideoClip(url: video, duration: try await AVURLAsset(url: video).load(.duration))
        var project = VideoProject(name: "Wide GIF")
        project.outputAspectRatio = 21.0 / 9.0
        project.updateTimeline(Timeline(tracks: [Track(name: "Video 1", type: .video, clips: [clip], zIndex: 0)]))
        let gif = folder.appendingPathComponent("wide.gif")

        try await GIFExporter.export(project: project, outputURL: gif, width: 480)

        let info = try readGIF(gif)
        #expect(info.width == 480)
        #expect(abs(info.height - 206) <= 2, "A 21:9 GIF should be 480 x 206, not 16:9")
    }
}

@Suite("Export window's starting choice")
struct ExportStartingChoiceTests {
    @Test("Automatic follows the recording; a choice in Settings > Export wins", arguments: [
        (1280.0, nil, nil, ExportPreset.youtube1080, SaneExportSettings.ExportResolution.hd1080, AVVideoCodecType.h264),
        (3840, nil, nil, .youtube4K, .uhd4K, .hevc),
        (1280, .uhd4K, nil, .youtube4K, .uhd4K, .hevc),
        (3840, .hd1080, nil, .youtube1080, .hd1080, .h264),
        (1280, nil, .hevc, .custom, .hd1080, .hevc)
    ] as [(Double, SaneExportSettings.ExportResolution?, AVVideoCodecType?, ExportPreset, SaneExportSettings.ExportResolution, AVVideoCodecType)])
    func startingChoice(
        width: Double, resolution: SaneExportSettings.ExportResolution?, codec: AVVideoCodecType?,
        preset: ExportPreset, expected: SaneExportSettings.ExportResolution, expectedCodec: AVVideoCodecType
    ) {
        let (chosen, settings) = SaneExportSettings.youTube(
            matchingWidth: width, height: width * 9 / 16, fps: 30, resolution: resolution, codec: codec)
        #expect(chosen == preset)
        #expect(settings.resolution == expected)
        #expect(settings.codec == expectedCodec)
    }
}
