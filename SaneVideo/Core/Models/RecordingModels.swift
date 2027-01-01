import AVFoundation
import Foundation

// MARK: - Recording Source

enum RecordingSource: Sendable, Equatable {
    case camera
    case screen

    // Force nonisolated conformance to suppress false positive Actor Isolation errors
    nonisolated static func == (lhs: RecordingSource, rhs: RecordingSource) -> Bool {
        switch (lhs, rhs) {
        case (.camera, .camera): true
        case (.screen, .screen): true
        default: false
        }
    }
}

// MARK: - Export Settings

public struct SaneExportSettings: Codable, Sendable {
    var codec: AVVideoCodecType = .hevc
    var resolution: ExportResolution = .uhd4K
    var bitrate: Int = 20_000_000 // 20 Mbps for 4K
    var frameRate: Float = 60.0

    /// Target aspect ratio for export (nil = use source aspect ratio)
    /// Used by vertical platform presets (TikTok, Reels, Shorts)
    var aspectRatio: ShortAspectRatio?

    /// Exact output shape chosen with Analyze + Apply Crop, for ratios the preset enum does not carry.
    var customAspectRatio: CGFloat?

    /// When enabled, uses face/saliency tracking to keep subjects in frame
    var smartCrop: SmartCropSettings = .init()

    public enum ExportResolution: String, Codable, Sendable {
        case hd720 = "720p"
        case hd1080 = "1080p"
        case uhd4K = "4K"

        public var size: CGSize {
            switch self {
            case .hd720: CGSize(width: 1280, height: 720)
            case .hd1080: CGSize(width: 1920, height: 1080)
            case .uhd4K: CGSize(width: 3840, height: 2160)
            }
        }

        public var displayName: String { rawValue }
    }

    // Custom Codable to handle AVVideoCodecType
    enum CodingKeys: String, CodingKey {
        case codec, resolution, bitrate, frameRate, aspectRatio, customAspectRatio, smartCrop
    }

    public init(
        codec: AVVideoCodecType = .hevc,
        resolution: ExportResolution = .uhd4K,
        bitrate: Int = 20_000_000,
        frameRate: Float = 60.0,
        aspectRatio: ShortAspectRatio? = nil,
        customAspectRatio: CGFloat? = nil,
        smartCrop: SmartCropSettings = SmartCropSettings()
    ) {
        self.codec = codec
        self.resolution = resolution
        self.bitrate = bitrate
        self.frameRate = frameRate
        self.aspectRatio = aspectRatio
        self.customAspectRatio = customAspectRatio
        self.smartCrop = smartCrop
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let codecString = try container.decode(String.self, forKey: .codec)
        codec = AVVideoCodecType(rawValue: codecString)
        resolution = try container.decode(ExportResolution.self, forKey: .resolution)
        bitrate = try container.decode(Int.self, forKey: .bitrate)
        frameRate = try container.decode(Float.self, forKey: .frameRate)
        aspectRatio = try container.decodeIfPresent(ShortAspectRatio.self, forKey: .aspectRatio)
        customAspectRatio = try container.decodeIfPresent(CGFloat.self, forKey: .customAspectRatio)
        smartCrop = try container.decodeIfPresent(SmartCropSettings.self, forKey: .smartCrop) ?? SmartCropSettings()
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(codec.rawValue, forKey: .codec)
        try container.encode(resolution, forKey: .resolution)
        try container.encode(bitrate, forKey: .bitrate)
        try container.encode(frameRate, forKey: .frameRate)
        try container.encodeIfPresent(aspectRatio, forKey: .aspectRatio)
        try container.encodeIfPresent(customAspectRatio, forKey: .customAspectRatio)
        try container.encode(smartCrop, forKey: .smartCrop)
    }

    /// Computed render size based on resolution and aspect ratio
    /// For vertical formats (9:16), swaps width/height
    /// For square (1:1), uses height for both dimensions
    var renderSize: CGSize {
        let baseHeight = resolution.size.height
        if let custom = customAspectRatio {
            return aspectRatioRenderSize(custom, baseHeight: baseHeight)
        }
        guard let aspect = aspectRatio else {
            return resolution.size
        }

        switch aspect {
        case .vertical9x16:
            // Vertical: swap orientation — base height becomes width, height is taller
            // For 1080p (1920×1080): → 1080×1920
            // For 4K (3840×2160): → 2160×3840
            return CGSize(width: baseHeight, height: baseHeight * (16.0 / 9.0))
        case .square1x1:
            return CGSize(width: baseHeight, height: baseHeight)
        case .portrait4x5:
            let width = baseHeight * (4.0 / 5.0)
            return CGSize(width: width, height: baseHeight)
        }
    }

    /// HEVC with Alpha requires MOV container; others use MP4
    var fileExtension: String {
        codec == .hevcWithAlpha ? "mov" : "mp4"
    }
}

func aspectRatioRenderSize(_ ratio: CGFloat, baseHeight: CGFloat) -> CGSize {
    let safeRatio = ratio > 0 ? ratio : 1
    let safeHeight = baseHeight > 0 ? baseHeight : 1080
    let width = safeRatio >= 1 ? safeHeight * safeRatio : safeHeight
    let height = safeRatio >= 1 ? safeHeight : safeHeight / safeRatio
    func even(_ value: CGFloat) -> CGFloat { CGFloat(Int((value / 2).rounded(.down))) * 2 }
    return CGSize(width: even(width), height: even(height))
}

extension SaneExportSettings {
    /// YouTube settings that match a source: 4K only for 4K footage (no upscaling), and the source's own frame
    /// rate up to 60 so a 60 fps screen recording stays smooth.
    /// A resolution or codec chosen in Settings > Export replaces the automatic one.
    static func youTube(
        matchingWidth width: CGFloat, height: CGFloat, fps: Float,
        resolution chosenResolution: ExportResolution? = nil, codec chosenCodec: AVVideoCodecType? = nil
    ) -> (ExportPreset, SaneExportSettings) {
        let frameRate = min(max(fps.rounded(), 24), 60)
        let resolution = chosenResolution ?? (max(width, height) >= 3200 ? .uhd4K : .hd1080)
        let usualCodec: AVVideoCodecType = resolution == .uhd4K ? .hevc : .h264
        let codec = chosenCodec ?? usualCodec
        let bitrate = resolution == .uhd4K ? 20_000_000 : frameRate > 30 ? 12_000_000 : 8_000_000
        let preset: ExportPreset = codec != usualCodec ? .custom : resolution == .uhd4K ? .youtube4K : .youtube1080
        return (preset, SaneExportSettings(codec: codec, resolution: resolution, bitrate: bitrate, frameRate: frameRate))
    }
}
