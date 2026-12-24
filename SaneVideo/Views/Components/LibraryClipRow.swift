import CoreMedia
import SwiftUI

/// Library clip row for Advanced mode
struct LibraryClipRow: View {
    let clip: VideoClip
    let isSelected: Bool
    @State private var thumbnail: NSImage?

    private var displayName: String {
        let filename = clip.url.deletingPathExtension().lastPathComponent
        // Check if filename is a UUID (recordings use UUID names)
        if UUID(uuidString: filename) != nil {
            let prefix = String(filename.prefix(8))
            return String(localized: "sidebar.clip.recording", defaultValue: "Recording") + " \(prefix)"
        }
        return filename
    }

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                if let thumb = thumbnail {
                    Image(nsImage: thumb)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 60, height: 34)
                        .clipped()
                        .cornerRadius(Theme.Dimensions.smallCornerRadius)
                } else {
                    Rectangle()
                        .fill(Color.stone.opacity(0.3))
                        .frame(width: 60, height: 34)
                        .cornerRadius(4)
                        .overlay(
                            Image(systemName: "film")
                                .foregroundColor(Color.stone)
                        )
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(displayName)
                    .font(.system(size: Theme.Typography.fontSizeXS))
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Text(formatDuration(clip.duration))
                        .font(.system(size: Theme.Typography.fontSizeXS))
                        .foregroundColor(Color.stone)

                    if !clip.captions.isEmpty {
                        Image(systemName: "captions.bubble.fill")
                            .font(.system(size: 12))
                            .foregroundColor(.green)
                            .help("Captions ready")
                    }
                }
            }

            Spacer()
        }
        .padding(6)
        .background(isSelected ? Theme.Colors.accent.opacity(0.2) : Color.clear)
        .cornerRadius(6)
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(isSelected ? Theme.Colors.accent.opacity(0.4) : Color.clear, lineWidth: 1)
        )
        .shadow(color: isSelected ? Theme.Colors.accent.opacity(0.2) : .clear, radius: 4, x: 0, y: 2)
        .animation(.smoothUI, value: isSelected)
        .smoothAppear()
        .accessibilityIdentifier("sidebar.clip_row.\(clip.id)")
        .task {
            thumbnail = await ServiceContainer.shared.thumbnailService.thumbnail(
                for: clip,
                time: .zero,
                size: CGSize(width: 120, height: 68)
            )?.value
        }
    }

    private func formatDuration(_ time: CMTime) -> String {
        TimeUtils.formatDuration(time)
    }
}
