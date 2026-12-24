import CoreGraphics
import SwiftUI

struct TimeRulerView: View {
    let duration: TimeInterval
    let pixelsPerSecond: CGFloat
    var onSeek: ((TimeInterval) -> Void)?

    /// A labelled tick runs up beside its label, so each time clearly belongs to its tick.
    private let labelledTickHeight: CGFloat = 36
    private let majorTickHeight: CGFloat = 12
    private let minorTickHeight: CGFloat = 6
    private let labelFontSize: CGFloat = 11

    var body: some View {
        Canvas { context, size in
            let width = size.width
            let height = size.height

            // Background stays clear; parent containers set it.
            let rect = CGRect(origin: .zero, size: size)
            context.fill(Path(rect), with: .color(Color.clear))

            let borderPath = Path { path in
                path.move(to: CGPoint(x: 0, y: height))
                path.addLine(to: CGPoint(x: width, y: height))
            }
            context.stroke(borderPath, with: .color(Color.stone.opacity(0.5)), lineWidth: 1)

            // Major tick every 1 second (50px)
            // Minor tick every 0.2 seconds (10px)
            // Label every 5 seconds (250px)

            let totalSeconds = Int(ceil(duration)) + 5 // Add buffer

            // x = 0 already lines up with the start of the track content, since the parent offsets the ruler.
            for second in 0 ... totalSeconds {
                let x = CGFloat(second) * pixelsPerSecond

                if x > width { break }

                // Labels get more frequent as the user zooms in.
                let isLabelled = second % labelInterval(for: pixelsPerSecond) == 0

                let majorPath = Path { path in
                    path.move(to: CGPoint(x: x, y: height - (isLabelled ? labelledTickHeight : majorTickHeight)))
                    path.addLine(to: CGPoint(x: x, y: height))
                }
                context.stroke(majorPath, with: .color(Color.stone.opacity(isLabelled ? 0.8 : 0.6)), lineWidth: 1)

                if isLabelled {
                    let timeString = formatTime(TimeInterval(second))
                    let text = Text(timeString)
                        .font(.system(size: labelFontSize))
                        .foregroundColor(Color.stone)

                    // Every label sits just right of its tick, in the 20 points above the ticks.
                    // One that would run off the end is left out instead of being cut.
                    let label = context.resolve(text)
                    if x + 4 + label.measure(in: size).width <= width {
                        context.draw(label, at: CGPoint(x: x + 4, y: 10), anchor: .leading)
                    }
                }

                for i in 1 ... 4 {
                    let minorX = x + (CGFloat(i) * pixelsPerSecond / 5.0)
                    if minorX > width { break }

                    let minorPath = Path { path in
                        path.move(to: CGPoint(x: minorX, y: height - minorTickHeight))
                        path.addLine(to: CGPoint(x: minorX, y: height))
                    }
                    context.stroke(minorPath, with: .color(Color.stone.opacity(0.35)), lineWidth: 1)
                }
            }
        }
        .frame(height: 40) // Leaves room for labels above the ticks.
        .contentShape(Rectangle())
        .onTapGesture { location in
            // Location is in Canvas coordinate space (x=0 is start of ruler, not start of scrollable area)
            let tappedTime = max(0, Double(location.x / pixelsPerSecond))
            onSeek?(min(tappedTime, duration))
        }
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let draggedTime = max(0, Double(value.location.x / pixelsPerSecond))
                    onSeek?(min(draggedTime, duration))
                }
        )
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        let mins = Int(seconds) / 60
        let secs = Int(seconds) % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    private func labelInterval(for pixelsPerSecond: CGFloat) -> Int {
        if pixelsPerSecond > 100 {
            return 1
        } else if pixelsPerSecond > 50 {
            return 2
        } else if pixelsPerSecond > 25 {
            return 5
        } else if pixelsPerSecond > 10 {
            return 10
        } else if pixelsPerSecond > 5 {
            return 30
        } else {
            return 60
        }
    }
}
