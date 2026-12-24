import AVFoundation
import CoreImage
import CoreMedia
import Foundation
@testable import SaneVideo
import SwiftUI
import Testing

@Suite("Caption Tests")
@MainActor
struct CaptionTests {
    // MARK: - Draggable Captions Tests

    @Test("Caption offset undo and redo behavior")
    func captionOffsetUndo() {
        let projectState = ProjectState()
        projectState.currentProject = VideoProject(name: "Test Project")
        let undoManager = UndoManager()
        projectState.undoManager = undoManager

        let initialOffset = CGSize.zero
        let newOffset = CGSize(width: 100, height: 200)

        #expect(projectState.currentProject?.captionOffset == initialOffset)

        projectState.updateCaptionOffset(newOffset)
        #expect(projectState.currentProject?.captionOffset == newOffset)

        undoManager.undo()
        #expect(projectState.currentProject?.captionOffset == initialOffset)

        undoManager.redo()
        #expect(projectState.currentProject?.captionOffset == newOffset)
    }

    // MARK: - Font Picker Tests

    @Test("Caption font updates and defaults")
    func captionFontUpdates() {
        let projectState = ProjectState()
        projectState.currentProject = VideoProject(name: "Test Project")
        #expect(projectState.currentProject?.captionFontName == nil)

        let fontName = "Helvetica Neue"
        projectState.updateCaptionFont(fontName)
        #expect(projectState.currentProject?.captionFontName == fontName)

        projectState.updateCaptionFont(nil)
        #expect(projectState.currentProject?.captionFontName == nil)
    }

    @Test("Caption font undo behavior")
    func captionFontUndo() {
        let projectState = ProjectState()
        projectState.currentProject = VideoProject(name: "Test Project")
        let undoManager = UndoManager()
        projectState.undoManager = undoManager

        let fontName = "Impact"

        #expect(projectState.currentProject?.captionFontName == nil)

        projectState.updateCaptionFont(fontName)
        #expect(projectState.currentProject?.captionFontName == fontName)

        undoManager.undo()
        #expect(projectState.currentProject?.captionFontName == nil)
    }

    // MARK: - Caption Style Logic Tests

    @Test("Caption style font override logic")
    func captionStyleFontOverride() {
        var project = VideoProject(name: "Test Project")
        project.captionStyleName = "Classic"
        project.captionFontName = "Papyrus"

        let style = project.captionStyle
        #expect(style.fontName == "Papyrus")
    }

    @Test("Caption style reset behavior on preset change")
    func captionStyleResetOnPresetChange() throws {
        let projectState = ProjectState()
        projectState.currentProject = VideoProject(name: "Test Project")

        projectState.updateCaptionFont("Arial")
        #expect(projectState.currentProject?.captionFontName == "Arial")

        var project = try #require(projectState.currentProject)
        project.captionStyleName = "Classic"
        project.captionFontName = "Arial"

        // Change style via the computed property SETTER
        project.captionStyle = .bold

        #expect(project.captionFontName == nil)
        #expect(project.captionStyleName == "Bold")
    }

    // MARK: - Transcript Token Cleanup Tests

    @Test(
        "Caption cleanText strips model tokens, blank-audio markers and timestamps",
        arguments: [
            ("<|startoftranscript|><|en|>Hello world<|endoftranscript|>", "Hello world"),
            ("[BLANK_AUDIO] Some text here", "Some text here"),
            ("[00:01:23] Hello [00:01:25] world", "Hello world"),
            ("<|startoftranscript|><|en|>[BLANK_AUDIO][00:00:05] Hello <|0.50|> world<|endoftranscript|>", "Hello world"),
            (
                "This is a normal caption with punctuation, numbers 123, and special chars!",
                "This is a normal caption with punctuation, numbers 123, and special chars!"
            )
        ]
    )
    func captionCleanText(_ input: String, _ expected: String) {
        #expect(Caption.cleanText(input) == expected)
    }

    @Test("Caption displayText returns cleaned text")
    func captionDisplayTextReturnsCleaned() {
        let caption = Caption(
            text: "<|startoftranscript|>Hello world<|endoftranscript|>",
            startTime: .zero,
            endTime: CMTime(seconds: 1, preferredTimescale: 600)
        )
        #expect(caption.displayText == "Hello world")
    }

    @Test("SRT file numbers captions and writes hour, minute, second and millisecond times")
    func srtFile() {
        let captions = [
            Caption(text: "Hello", startTime: CMTime(seconds: 1.5, preferredTimescale: 600), endTime: CMTime(seconds: 2.25, preferredTimescale: 600)),
            Caption(text: "Again", startTime: CMTime(seconds: 3725.004, preferredTimescale: 1000), endTime: CMTime(seconds: 3726, preferredTimescale: 600))
        ]
        #expect(Caption.srt(captions) == "1\n00:00:01,500 --> 00:00:02,250\nHello\n\n2\n01:02:05,004 --> 01:02:06,000\nAgain\n")
    }

    @Test("An export with captions gets a matching .srt beside it; one without captions gets none")
    func captionFileBesideExport() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("srt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var clip = VideoClip(url: URL(fileURLWithPath: "/tmp/take.mov"), duration: CMTime(seconds: 10, preferredTimescale: 600))
        clip.captions = [Caption(text: "Hello", startTime: CMTime(seconds: 1, preferredTimescale: 600), endTime: CMTime(seconds: 2, preferredTimescale: 600))]
        var project = VideoProject(name: "Talk")
        project.timeline.tracks = [Track(name: "Video", type: .video, clips: [clip], zIndex: 0)]

        let srtURL = try project.writeCaptionFile(beside: folder.appendingPathComponent("Talk.mp4"))

        #expect(srtURL?.lastPathComponent == "Talk.srt")
        let written = try String(contentsOf: try #require(srtURL), encoding: .utf8)
        #expect(written == Caption.srt(project.timelineCaptions))
        #expect(written.hasPrefix("1\n00:00:01,000 --> "))
        #expect(written.hasSuffix("\nHello\n"))
        let silent = VideoProject(name: "Quiet")
        #expect(try silent.writeCaptionFile(beside: folder.appendingPathComponent("Quiet.mp4")) == nil)
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("Quiet.srt").path))
    }

    @Test("Preview shows captions added after the clip was selected")
    func previewCaptionReadsTheProjectNotTheSelectedCopy() {
        func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600) }
        let selected = VideoClip(url: URL(fileURLWithPath: "/tmp/take.mov"), duration: time(10))
        var captioned = selected
        captioned.captions = [Caption(text: "Hello", startTime: time(0), endTime: time(2))]
        var project = VideoProject(name: "Talk")
        project.timeline.tracks = [Track(name: "Video", type: .video, clips: [captioned], zIndex: 0)]

        #expect(selected.captions.isEmpty)
        #expect(project.previewCaption(at: .zero, preferring: selected.id)?.0.text == "Hello")
        #expect(project.previewCaption(at: .zero, preferring: nil)?.0.text == "Hello")
        #expect(project.previewCaption(at: time(3), preferring: selected.id) == nil)
        #expect(project.previewCaption(at: time(10), preferring: selected.id) == nil)
    }
}

@Suite("Caption preview placement")
@MainActor
struct CaptionPreviewPlacementTests {
    /// Rows (as a fraction of height) that hold visible caption pixels.
    private func inkRows(_ view: some View, size: CGSize) throws -> [Double] {
        let renderer = ImageRenderer(content: view.frame(width: size.width, height: size.height))
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = try #require(CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var rows: [Double] = []
        for row in 0 ..< height {
            let inked = (0 ..< width).contains { pixels[(row * width + $0) * 4 + 3] > 128 }
            if inked { rows.append(Double(row) / Double(height)) }
        }
        return rows
    }

    @Test("A caption is drawn in the export's bottom band, not the middle of the frame")
    func captionSitsInBottomBand() throws {
        let caption = Caption(
            text: "Here is the take.", startTime: .zero, endTime: CMTime(seconds: 2, preferredTimescale: 600)
        )
        let rows = try inkRows(
            CaptionOverlayView(caption: caption, currentTime: .zero, style: .classic),
            size: CGSize(width: 960, height: 540)
        )
        #expect(!rows.isEmpty, "the caption must be visible")
        #expect((rows.min() ?? 0) > 0.6, "caption must sit low in the frame, top row at \(rows.min() ?? 0)")
    }

    /// First and last row with ink, as fractions of the height from the top of the exported picture.
    private func exportedInk(_ project: VideoProject, size: CGSize) throws -> (top: Double, bottom: Double) {
        let layers = TextLayerBuilder.build(from: project.timeline.tracks, project: project)
        let picture = try #require(TextLayerRenderer.renderTextLayers(layers, size: size))
        let width = Int(size.width), height = Int(size.height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        // The same call the exporter makes, into memory whose first row is the top of the picture.
        CIContext(options: [.useSoftwareRenderer: true]).render(
            picture, toBitmap: &pixels, rowBytes: width * 4, bounds: CGRect(origin: .zero, size: size),
            format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)
        )
        let rows = (0 ..< height).filter { row in (0 ..< width).contains { pixels[(row * width + $0) * 4 + 3] > 128 } }
        return (Double(try #require(rows.first)) / size.height, Double(try #require(rows.last)) / size.height)
    }

    private func project(caption text: String? = nil, textBoxAt y: CGFloat? = nil) -> VideoProject {
        let end = CMTime(seconds: 2, preferredTimescale: 600)
        var clip = VideoClip(url: URL(fileURLWithPath: "/tmp/take.mov"), duration: end)
        if let text { clip.captions = [Caption(text: text, startTime: .zero, endTime: end)] }
        if let y { clip.overlays = [.init(text: "Title", startTime: 0, duration: 2, position: CGPoint(x: 0.5, y: y))] }
        var project = VideoProject(name: "Talk")
        project.timeline.tracks = [Track(name: "Video", type: .video, clips: [clip], zIndex: 0)]
        return project
    }

    @Test("An exported caption sits where the editor shows it, at the same size, in 1080p and 4K", arguments: [1080.0, 2160.0])
    func exportedCaptionMatchesPreview(height: Double) throws {
        let text = "Here is the take."
        let preview = try inkRows(
            CaptionOverlayView(
                caption: Caption(text: text, startTime: .zero, endTime: CMTime(seconds: 2, preferredTimescale: 600)),
                currentTime: .zero, style: .classic
            ),
            size: CGSize(width: 1920, height: 1080)
        )
        let exported = try exportedInk(project(caption: text), size: CGSize(width: height * 16 / 9, height: height))
        #expect(abs(exported.top - (try #require(preview.min()))) < 0.02, "export starts at \(exported.top)")
        #expect(abs(exported.bottom - (try #require(preview.max()))) < 0.02, "export ends at \(exported.bottom)")
    }

    @Test("Moving a caption or text box up in the editor moves it up in the export")
    func exportFollowsTheEditor() throws {
        let size = CGSize(width: 1920, height: 1080)
        var moved = project(caption: "Here is the take.")
        moved.captionOffset = CGSize(width: 0, height: -0.7)
        #expect(try exportedInk(moved, size: size).bottom < 0.3)
        #expect(try exportedInk(project(textBoxAt: 0.15), size: size).bottom < 0.4)
        #expect(try exportedInk(project(textBoxAt: 0.85), size: size).top > 0.6)
    }

    @Test("Exports highlight the spoken word in trimmed, cut, sped-up and later clips")
    func wordTimesFollowTheTimeline() throws {
        func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600) }
        // Source seconds 4 to 5 and 7 to 8; the clip starts at source second 3, seconds 5 to 6 are cut, it plays at
        // double speed and begins 10 seconds into the timeline.
        var clip = VideoClip(url: URL(fileURLWithPath: "/tmp/take.mov"), duration: time(20))
        clip.trimStart = time(3)
        clip.removedRanges = [CodableTimeRange(CMTimeRange(start: time(5), duration: time(1)))]
        clip.speed = 2
        clip.startTime = time(10)
        var caption = Caption(text: "first second", startTime: time(4), endTime: time(8))
        caption.words = [
            CaptionWord(text: "first", start: 4, end: 5, probability: 1),
            CaptionWord(text: "second", start: 7, end: 8, probability: 1)
        ]
        clip.captions = [caption]
        var project = VideoProject(name: "Talk")
        project.timeline.tracks = [Track(name: "Video", type: .video, clips: [clip], zIndex: 0)]
        let words = try #require(TextLayerBuilder.build(from: project.timeline.tracks, project: project).first?.words)
        let expected = [(10.5, 11.0), (11.5, 12.0)]
        try #require(words.count == 2)
        for (word, want) in zip(words, expected) {
            #expect(abs(word.start - want.0) < 0.01 && abs(word.end - want.1) < 0.01, "\(word.text) \(word.start)-\(word.end)")
        }
    }

    @Test("The editor's player leaves captions to the editor, so they never show twice; exports keep them")
    func playerDoesNotDrawCaptionsTwice() async throws {
        let folder = try TestMedia.makeTempDirectory("CaptionTwice")
        defer { try? FileManager.default.removeItem(at: folder) }
        let video = folder.appendingPathComponent("source.mp4")
        try await TestMedia.writeVideo(to: video, width: 320, height: 240, fps: 30, frameCount: 60)
        let end = try await AVURLAsset(url: video).load(.duration)
        var clip = VideoClip(url: video, duration: end)
        clip.captions = [Caption(text: "Here is the take.", startTime: .zero, endTime: end)]
        clip.overlays = [.init(text: "Title", startTime: 0, duration: 1, position: CGPoint(x: 0.5, y: 0.2))]
        var project = VideoProject(name: "Talk")
        project.timeline.tracks = [Track(name: "Video", type: .video, clips: [clip], zIndex: 0)]
        func drawn(_ composition: AVVideoComposition?) throws -> [String] {
            let instruction = try #require(composition?.instructions.first as? SaneVideoCompositionInstruction)
            return instruction.textLayers.map(\.text).sorted()
        }

        let item = try await TimelineEngine().composePlayerItem(for: project)
        #expect(try drawn(item.videoComposition) == ["Title"])
        #expect(try drawn(try await CompositionBuilder.build(from: project).videoComposition) == ["Here is the take.", "Title"])
    }

    @Test("A long caption wraps inside the frame instead of running off both edges")
    func longCaptionStaysInsideFrame() throws {
        let caption = Caption(
            text: "SaneVideo finds the quiet parts and filler words, then cleans them up for you.",
            startTime: .zero, endTime: CMTime(seconds: 2, preferredTimescale: 600)
        )
        let size = CGSize(width: 774, height: 434)
        let renderer = ImageRenderer(content: CaptionOverlayView(caption: caption, currentTime: .zero, style: .classic)
            .frame(width: size.width, height: size.height))
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try #require(CGContext(
            data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let edgeInk = (0 ..< image.height).contains { row in
            pixels[(row * image.width) * 4 + 3] > 128 || pixels[(row * image.width + image.width - 1) * 4 + 3] > 128
        }
        #expect(!edgeInk, "caption text must not touch the left or right edge")
    }

    @Test("The editor's still preview shows the caption low in the frame")
    func thumbnailPreviewShowsCaption() throws {
        let caption = Caption(
            text: "Here is the take.", startTime: .zero, endTime: CMTime(seconds: 2, preferredTimescale: 600)
        )
        let preview = EditorThumbnailPreviewView(
            project: VideoProject(name: "Empty"), availableSize: CGSize(width: 960, height: 540),
            selectedClip: nil, currentTime: .zero, onPlay: {}, isPlayerReady: false,
            isPreparingPreview: false, captionData: (caption, .zero)
        )
        let plain = EditorThumbnailPreviewView(
            project: VideoProject(name: "Empty"), availableSize: CGSize(width: 960, height: 540),
            selectedClip: nil, currentTime: .zero, onPlay: {}, isPlayerReady: false,
            isPreparingPreview: false, captionData: nil
        )
        let size = CGSize(width: 960, height: 540)
        let withCaption = try renderedBytes(preview, size: size)
        let without = try renderedBytes(plain, size: size)
        let changedRows = Set(zip(withCaption.indices, zip(withCaption, without))
            .filter { $0.1.0 != $0.1.1 }
            .map { Double($0.0 / (Int(size.width) * 4)) / size.height })
        #expect(!changedRows.isEmpty, "the caption must change the preview")
        #expect((changedRows.min() ?? 0) > 0.6, "caption must sit low, top changed row at \(changedRows.min() ?? 0)")
    }

    private func renderedBytes(_ view: some View, size: CGSize) throws -> [UInt8] {
        let renderer = ImageRenderer(content: view.frame(width: size.width, height: size.height))
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try #require(CGContext(
            data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return pixels
    }
}

/// Transcript panel in Light appearance (17 Dec 2026): the list turned white under white text, and every
/// caption row was cut to its first line. Both are checked here in a Light-appearance window.
@Suite("Transcript Panel Tests")
@MainActor
struct TranscriptPanelTests {
    private let panelWidth: CGFloat = 290

    private func caption(_ text: String) -> Caption {
        Caption(text: text, startTime: .zero, endTime: CMTime(seconds: 2, preferredTimescale: 600))
    }

    private func lightWindow(hosting view: NSView, size: CGSize) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        view.layoutSubtreeIfNeeded()
        return window
    }

    private func rowHeight(_ text: String) -> CGFloat {
        let row = CaptionEditorRow(caption: caption(text), isCurrent: false, onSelect: {}, onTextChange: { _ in }, onDelete: {})
        let hosting = NSHostingView(rootView: row.frame(width: panelWidth))
        let window = lightWindow(hosting: hosting, size: CGSize(width: panelWidth, height: 400))
        defer { window.close() }
        return hosting.fittingSize.height
    }

    @Test("A caption that wraps to three lines gets a row tall enough for all three")
    func wrappedCaptionIsNotClippedToOneLine() {
        let lineHeight = NSLayoutManager().defaultLineHeight(for: .systemFont(ofSize: 13))
        let oneLine = rowHeight("That's what we fix next.")
        let threeLines = rowHeight(
            "Here are this quarter's numbers, and sign-ups grew faster than we planned for this year."
        )
        #expect(
            threeLines - oneLine >= lineHeight * 1.8,
            "three-line row \(threeLines) pt vs one-line row \(oneLine) pt; a line is \(lineHeight) pt"
        )
    }

    @Test("The caption list stays dark with readable text in Light appearance")
    func captionListStaysDarkInLightAppearance() throws {
        let size = CGSize(width: panelWidth, height: 240)
        let list = TranscriptCaptionList(
            captions: [caption("Here are this quarter's numbers."), caption("That's what we fix next.")],
            isCurrent: { _ in false }, onSelect: { _ in }, onTextChange: { _, _ in }, onDelete: { _ in }
        )
        // Same stack as the editor: the sidebar's scheme over the panel background.
        let panel = list
            .saneVideoEditorPanelColorScheme()
            .frame(width: size.width, height: size.height)
            .background(SaneVideoEditorPanelBackground())
        let hosting = NSHostingView(rootView: panel)
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = lightWindow(hosting: hosting, size: size)
        defer { window.close() }

        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        var lumas: [Double] = []
        for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                lumas.append(0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent)
            }
        }
        lumas.sort()
        let median = try #require(lumas.isEmpty ? nil : lumas[lumas.count / 2])
        let brightest = try #require(lumas.last)
        #expect(median < 0.25, "panel background must stay dark, median luminance \(median)")
        #expect(brightest > 0.7, "caption text must be light on the dark panel, brightest luminance \(brightest)")
    }
}
