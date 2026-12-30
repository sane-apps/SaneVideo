import AVFoundation
import Foundation

extension VideoClip {
    /// Source-time ranges a short must leave out: Clean Up cuts plus anything trimmed off either end.
    var removedForShorts: [CMTimeRange] {
        var ranges = removedRanges.map(\.timeRange)
        if trimStart > .zero {
            ranges.append(CMTimeRange(start: .zero, end: trimStart))
        }
        if trimEnd < duration {
            ranges.append(CMTimeRange(start: trimEnd, end: duration))
        }
        return ranges
    }

    
    // MARK: - Time Mapping

    /// Maps a time in the "effective" (played) duration to the original asset time.
    /// Handles skipping over removed ranges.
    func originalTime(forEffectiveTime effectiveTime: CMTime) -> CMTime {
        var currentOriginal = trimStart
        var remainingEffective = effectiveTime.seconds

        let sortedRemovals = removedRanges
            .map { $0.timeRange }
            .sorted { $0.start < $1.start }

        for removal in sortedRemovals {
            let removalStart = max(removal.start, currentOriginal)

            if removalStart <= currentOriginal {
                currentOriginal = max(currentOriginal, removal.end)
                continue
            }

            let distance = removalStart.seconds - currentOriginal.seconds

            if remainingEffective < distance {
                return CMTime(seconds: currentOriginal.seconds + remainingEffective, preferredTimescale: 600)
            }

            remainingEffective -= distance
            currentOriginal = removal.end
        }

        return CMTime(seconds: currentOriginal.seconds + remainingEffective, preferredTimescale: 600)
    }

    /// Maps a time in the original asset (source time) to the "effective" (played) time.
    /// Returns nil if the time is inside a removed range.
    func effectiveTime(forOriginalTime originalTime: CMTime) -> CMTime? {
        if originalTime < trimStart || originalTime > trimEnd { return nil }

        let sortedRemovals = removedRanges
            .map { $0.timeRange }
            .sorted { $0.start < $1.start }

        var effectiveDurationAccumulator: Double = 0
        var currentCursor = trimStart

        let target = originalTime

        for removal in sortedRemovals {
            if removal.end <= currentCursor { continue }

            let start = max(removal.start, currentCursor)

            if target < start {
                let diff = target.seconds - currentCursor.seconds
                return CMTime(seconds: effectiveDurationAccumulator + diff, preferredTimescale: 600)
            }

            if target < removal.end {
                return nil
            }

            let validDuration = start.seconds - currentCursor.seconds
            if validDuration > 0 {
                effectiveDurationAccumulator += validDuration
            }

            currentCursor = max(currentCursor, removal.end)
        }

        if target >= currentCursor {
            let diff = target.seconds - currentCursor.seconds
            return CMTime(seconds: effectiveDurationAccumulator + diff, preferredTimescale: 600)
        }

        return nil
    }

    // MARK: - Computed Properties

    /// Effective duration after trimming, removing internal ranges, and applying speed
    var effectiveDuration: CMTime {
        let safeEnd = min(trimEnd, duration)
        let safeStart = min(trimStart, safeEnd)
        var totalDuration = CMTimeSubtract(safeEnd, safeStart)

        // Subtract duration of removed ranges that overlap with the active trim range
        let trimRange = CMTimeRange(start: safeStart, duration: totalDuration)

        for range in removedRanges {
            let removalRange = range.timeRange

            let intersection = CMTimeRangeGetIntersection(trimRange, otherRange: removalRange)
            if !intersection.isEmpty {
                totalDuration = CMTimeSubtract(totalDuration, intersection.duration)
            }
        }

        guard speed > 0 else { return totalDuration }
        let scaledSeconds = totalDuration.seconds / speed
        return CMTime(seconds: scaledSeconds, preferredTimescale: totalDuration.timescale)
    }

    /// Whether the clip has been trimmed or has internal cuts
    var isTrimmed: Bool {
        trimStart != .zero || trimEnd != duration || !removedRanges.isEmpty
    }

    /// Normalized progress through clip (0.0 to 1.0)
    var trimProgress: Double {
        guard duration.seconds > 0 else { return 0 }
        return effectiveDuration.seconds / duration.seconds
    }
    
    // MARK: - Mutations
    
    mutating func setTrimRange(start: CMTime, end: CMTime) {
        let validStart = max(.zero, min(start, duration))
        let validEnd = max(validStart, min(end, duration))
        trimStart = validStart
        trimEnd = validEnd
    }

    mutating func resetTrim() {
        trimStart = .zero
        trimEnd = duration
        removedRanges.removeAll()
    }

    /// Add a range to be removed (skipped), merging overlaps
    mutating func addRemovedRange(_ range: CMTimeRange) {
        var newRanges = removedRanges.map { $0.timeRange }
        newRanges.append(range)

        newRanges.sort { $0.start < $1.start }

        var mergedRanges: [CMTimeRange] = []
        if let first = newRanges.first {
            var currentRange = first

            for i in 1 ..< newRanges.count {
                let nextRange = newRanges[i]

                if nextRange.start <= currentRange.end {
                    // Overlap or adjacent - merge
                    let newEnd = max(currentRange.end, nextRange.end)
                    currentRange = CMTimeRange(start: currentRange.start, end: newEnd)
                } else {
                    mergedRanges.append(currentRange)
                    currentRange = nextRange
                }
            }
            mergedRanges.append(currentRange)
        }

        removedRanges = mergedRanges.map { CodableTimeRange($0) }
    }

    /// Where a caption plays inside this clip's edited duration (before speed). Uses the first and last
    /// kept words, because caption edges often sit in a silence that was cut; nil if nothing plays.
    func effectiveRange(for caption: Caption) -> CMTimeRange? {
        let firstStart = caption.words?.first?.start ?? caption.startTime.seconds
        let lastEnd = caption.words?.last?.end ?? caption.endTime.seconds
        // Keep the part that plays: a caption crossing a split, a trim or a cut used to vanish entirely.
        let startSeconds = max(firstStart, trimStart.seconds)
        let endSeconds = min(max(firstStart, lastEnd - 0.02), trimEnd.seconds)
        guard startSeconds < endSeconds,
              let start = effectiveTime(forOriginalTime: playedTime(startSeconds, forward: true)),
              let finish = effectiveTime(forOriginalTime: playedTime(endSeconds, forward: false)),
              finish > start else { return nil }
        return CMTimeRange(start: start, end: finish)
    }

    /// Where a moment of the source file plays on the timeline, after trims, cuts and speed.
    func timelineSeconds(forSource seconds: Double, forward: Bool) -> Double? {
        let inside = min(max(seconds, trimStart.seconds), trimEnd.seconds)
        return effectiveTime(forOriginalTime: playedTime(inside, forward: forward))
            .map { startTime.seconds + $0.seconds / speed }
    }

    func plays(at time: CMTime) -> Bool {
        time >= startTime && time < CMTimeAdd(startTime, effectiveDuration)
    }

    /// The moment of the source file that plays at a timeline time.
    func sourceTime(atTimelineTime time: CMTime) -> CMTime {
        originalTime(forEffectiveTime: CMTimeMultiplyByFloat64(CMTimeSubtract(time, startTime), multiplier: speed))
    }

    /// Where to seek to hear a caption, or nil if all of it was cut.
    func timelineStart(of caption: Caption) -> CMTime? {
        guard effectiveRange(for: caption) != nil,
              let seconds = timelineSeconds(forSource: caption.startTime.seconds, forward: true) else { return nil }
        // The mappings round down to 1/600 s; without 4 ms of footage to spare the seek can land on the line before.
        return CMTime(seconds: seconds + 0.004 / speed, preferredTimescale: 60000)
    }

    /// Moves a time that falls inside a cut to the nearest edge that plays.
    private func playedTime(_ seconds: Double, forward: Bool) -> CMTime {
        for removal in removedRanges.map(\.timeRange)
        where seconds >= removal.start.seconds && seconds < removal.end.seconds {
            let edge = forward ? removal.end.seconds : max(trimStart.seconds, removal.start.seconds - 0.001)
            return CMTime(seconds: edge, preferredTimescale: 600)
        }
        return CMTime(seconds: seconds, preferredTimescale: 600)
    }
}
