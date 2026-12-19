import AVFoundation
import Combine
import Foundation

enum MagicFixService {

    /// Audio enhancement should only run when the user enabled it and the source
    /// clip actually contains audio. Video-only clips still benefit from the
    /// rest of Magic Fix without surfacing a failed audio-enhancement toast.
    @MainActor static func shouldAttemptAudioEnhancement(
        for clip: VideoClip,
        options: MagicFixOptions
    ) async -> Bool {
        guard options.enhanceAudio else { return false }
        return await SilenceDetector.hasAudioTrack(url: clip.url)
    }
    
    /// Keep the take if the proposed cuts leave less than half a second inside its trim.
    static func wouldRemoveSpeechWindow(in clip: VideoClip, silenceRanges: [CMTimeRange]) -> Bool {
        guard !silenceRanges.isEmpty else { return false }
        let removals = clip.removedRanges.map { $0.timeRange } + silenceRanges
        let proposed = calculateKeepRanges(removals: removals, duration: clip.duration)
        let window = CMTimeRange(start: clip.trimStart, end: clip.trimEnd)
        let remaining = proposed.reduce(0.0) { total, range in
            let overlap = range.intersection(window)
            return total + (overlap.isValid ? overlap.duration.seconds : 0)
        }
        return remaining < 0.5
    }

    /// Applies a series of Magic Fix operations to a video clip.
    /// Returns a list of time ranges to KEEP (the "good" parts).
    @MainActor static func applyMagicFix(
        to clip: VideoClip,
        options: MagicFixOptions,
        prepareCaptions: @MainActor (VideoClip) async throws -> VideoClip = { $0 },
        onNoSpeech: @MainActor () -> Void = {},
        progressHandler: @escaping @Sendable (Int, Int) -> Void
    ) async throws -> [CMTimeRange] {
        // Respect existing manual cuts
        var rangesToRemove: [CMTimeRange] = clip.removedRanges.map { $0.timeRange }
        let duration = clip.duration.seconds
        
        if options.removeSilence {
            let audioURL = clip.enhancedAudioURL ?? clip.url
            let hasAudio = await SilenceDetector.hasAudioTrack(url: audioURL)
            if !hasAudio {
                AppLogger.project.warning("⚠️ Magic Fix: Skipping silence removal — no audio track")
            } else {
                let silenceRanges = try await retryOperation(maxAttempts: 2, initialDelay: 1.0) {
                    try await withTimeout(seconds: 300.0) {
                        try await detectSilence(
                            in: clip,
                            options: options,
                            progressHandler: { p, _ in progressHandler(Int(Double(p)/100.0 * 30.0), 100) }
                        )
                    }
                }
                if wouldRemoveSpeechWindow(in: clip, silenceRanges: silenceRanges) {
                    onNoSpeech()
                    progressHandler(100, 100)
                    return calculateKeepRanges(removals: rangesToRemove, duration: clip.duration)
                }
                rangesToRemove.append(contentsOf: silenceRanges)
            }
        }
        
        progressHandler(30, 100)
        
        let captionedClip = try await prepareCaptions(clip)
        if options.removeFillers {
            let transcript = captionedClip.captions.sorted { $0.startTime.seconds < $1.startTime.seconds }
                .map { $0.text }
                .joined(separator: " ")
            AppLogger.project.info("✨ Magic Fix: Analyzing transcript (length: \(transcript.count))")
            
            if options.removeFillers {
                let fillerRanges = await detectFillerWords(in: captionedClip)
                AppLogger.project.info("✨ Magic Fix: Detected \(fillerRanges.count) filler ranges")
                rangesToRemove.append(contentsOf: fillerRanges)
            }
        }
        
        progressHandler(90, 100)
        
        let keepRanges = calculateKeepRanges(
            removals: rangesToRemove,
            duration: CMTime(seconds: duration, preferredTimescale: 600)
        )
        
        progressHandler(100, 100)
        return keepRanges
    }
    
    /// Merges removals and inverts them into keep ranges.
    /// Internal for testing
    static func calculateKeepRanges(removals: [CMTimeRange], duration: CMTime) -> [CMTimeRange] {
        let sortedRemovals = removals.sorted { $0.start < $1.start }
        var consolidatedRemovals: [CMTimeRange] = []
        
        if let first = sortedRemovals.first {
            var current = first
            for range in sortedRemovals.dropFirst() {
                if range.start < current.end {
                    // Overlap or adjacent
                    let newEnd = max(range.end, current.end)
                    current = CMTimeRange(start: current.start, end: newEnd)
                } else {
                    consolidatedRemovals.append(current)
                    current = range
                }
            }
            consolidatedRemovals.append(current)
        }
        
        var keepRanges: [CMTimeRange] = []
        var cursor = CMTime.zero
        
        for remove in consolidatedRemovals {
            if remove.start > cursor {
                let end = min(remove.start, duration)
                if end > cursor {
                    keepRanges.append(CMTimeRange(start: cursor, end: end))
                }
            }
            cursor = max(cursor, remove.end)
        }
        
        if cursor < duration {
            keepRanges.append(CMTimeRange(start: cursor, end: duration))
        }
        
        return keepRanges
    }
    
    static func calculateRemovedRanges(from keepRanges: [CMTimeRange], duration: CMTime) -> [CMTimeRange] {
        var removed: [CMTimeRange] = []
        var cursor = CMTime.zero
        
        for keep in keepRanges {
            if keep.start > cursor {
               removed.append(CMTimeRange(start: cursor, end: keep.start))
            }
            cursor = keep.end
        }
        
        if cursor < duration {
            removed.append(CMTimeRange(start: cursor, end: duration))
        }
        
        return removed
    }
    
    @MainActor static func detectSilence(
        in clip: VideoClip,
        options: MagicFixOptions,
        progressHandler: @escaping @Sendable (Int, Int) -> Void
    ) async throws -> [CMTimeRange] {
        let silenceDetector = ServiceContainer.shared.silenceDetector
        
        let config = SilenceDetector.Configuration(
            dbThreshold: Float(options.silenceThreshold),
            minDuration: options.minSilenceDuration,
            margin: options.silenceMargin,
            tolerance: options.silenceTolerance
        )
        
        return try await silenceDetector.detectSilence(
            in: clip,
            config: config,
            progressHandler: { processed, total in
                progressHandler(Int((processed / total) * 100), 100)
            }
        )
    }
    
    static func detectFillerWords(in clip: VideoClip) async -> [CMTimeRange] {
        let detector = await ServiceContainer.shared.smartFillerDetector
        let words = clip.allWords
        
        let fillerIndices = await detector.detectFillers(in: words)
        
        var fillerRanges: [CMTimeRange] = []
        for index in fillerIndices where index < words.count {
            let word = words[index]
            fillerRanges.append(word.timeRange)
            AppLogger.project.debug("Found smart filler: '\(word.text)' at \(word.start)s")
        }
        
        // Fallback for clips with captions but NO word-level timestamps (rare with Apple Speech)
        if fillerRanges.isEmpty && !clip.captions.isEmpty && words.isEmpty {
            // Without word times only a whole caption can be cut, so cut it only when every word is a filler.
            let fillerWords: Set<String> = ["um", "uh", "uhh", "umm", "er", "ah", "hmm"]

            for caption in clip.captions {
                let sentenceWords = caption.text.lowercased()
                    .components(separatedBy: .whitespacesAndNewlines)
                    .map { $0.trimmingCharacters(in: .punctuationCharacters) }
                    .filter { !$0.isEmpty }
                if !sentenceWords.isEmpty, sentenceWords.allSatisfy(fillerWords.contains) {
                    fillerRanges.append(CMTimeRange(start: caption.startTime, end: caption.endTime))
                }
            }
        }
        
        return fillerRanges
    }
    
    /// Find highlight moments (applause, laughter) in a clip
    @MainActor static func findHighlights(in url: URL) async throws -> [AudioClassification] {
        return try await ServiceContainer.shared.soundAnalysisService.findHighlights(in: url)
    }
    
    /// Filter ranges to only those within clip's active trim window
    static func filterRangesToTrimWindow(
        ranges: [CMTimeRange],
        clip: VideoClip
    ) -> [CMTimeRange] {
        let activeRange = CMTimeRange(start: clip.trimStart, end: clip.trimEnd)
        return ranges
            .filter { $0.intersection(activeRange).duration.seconds > 0 }
            .sorted { $0.start < $1.start }
    }
}
