import AVFoundation
import CoreImage
import Foundation
import SwiftUI

// MARK: - Smart Color Grading & Generative Visuals

extension ProjectState {

    func regenerateSmartThumbnail(for clip: VideoClip, transactionId: UUID? = nil) async {
        guard let projectId = currentProject?.id else { return }

        let localTransactionId = transactionId ?? beginTransaction()
        defer { endTransaction(localTransactionId) }

        guard !shouldBlockOperation(transactionId: localTransactionId) else { return }
        await MainActor.run {
            ServiceContainer.shared.toastManager.show("🖼️ Finding best thumbnail...")
        }

        do {
            let service = ServiceContainer.shared.thumbnailService
            let newThumbnailURL = try await service.generateSmartThumbnail(
                for: clip.url, strategy: .faceQuality)

            await MainActor.run {
                guard var project = currentProject, project.id == projectId else { return }
                for (tIdx, track) in project.timeline.tracks.enumerated() {
                    if let cIdx = track.clips.firstIndex(where: { $0.id == clip.id }) {
                        var updatedClip = track.clips[cIdx]
                        updatedClip.thumbnailURL = newThumbnailURL

                        registerUndo("Update Thumbnail")
                        project.timeline.tracks[tIdx].clips[cIdx] = updatedClip
                        currentProject = project
                        saveProject(project)

                        ServiceContainer.shared.toastManager.show("🖼️ Thumbnail updated!")
                        return
                    }
                }
            }
        } catch {
            await MainActor.run {
                ServiceContainer.shared.toastManager.show("Thumbnail generation failed", type: .error)
                AppLogger.vision.error("Smart Thumbnail failed: \(error)")
            }
        }
    }

    func deleteCaptionAndRange(_ caption: Caption, from clip: VideoClip) {
        guard var project = currentProject else { return }

        var trackIndex: Int?
        var clipIndex: Int?
        for (tIdx, track) in project.timeline.tracks.enumerated() {
            if let cIdx = track.clips.firstIndex(where: { $0.id == clip.id }) {
                trackIndex = tIdx
                clipIndex = cIdx
                break
            }
        }
        guard let tIdx = trackIndex, let cIdx = clipIndex else { return }

        registerUndo("Delete Caption & Video")
        var modifiedClip = project.timeline.tracks[tIdx].clips[cIdx]
        modifiedClip.captions.removeAll { $0.id == caption.id }
        let rangeToRemove = CMTimeRange(start: caption.startTime, end: caption.endTime)
        modifiedClip.addRemovedRange(rangeToRemove)

        project.timeline.tracks[tIdx].clips[cIdx] = modifiedClip
        currentProject = project
        saveProject(project)
        ServiceContainer.shared.toastManager.show("✂️ Cut video segment")
    }
}

// MARK: - Auto-Framing (Face Tracking)

extension ProjectState {

    private func buildAutoFrameKeyframes(from analysis: [CMTime: CGRect]) -> KeyframeAnimation {
        var keyframes = KeyframeAnimation()
        let sortedTimes = analysis.keys.sorted { $0 < $1 }

        for time in sortedTimes {
            guard let faceRect = analysis[time] else { continue }

            let targetFaceSize: CGFloat = 0.4
            let requiredScale = targetFaceSize / max(faceRect.width, faceRect.height, 0.01)
            let scale = max(1.0, min(requiredScale, 3.0))

            let center = CGPoint(x: 0.5, y: 0.5)
            let faceCenter = CGPoint(x: faceRect.midX, y: faceRect.midY)

            let posX = scale * (center.x - faceCenter.x)
            let posY = scale * (center.y - faceCenter.y)

            keyframes.setKeyframe(property: .scale, at: time, value: Double(scale))
            keyframes.setKeyframe(property: .positionX, at: time, value: Double(posX))
            keyframes.setKeyframe(property: .positionY, at: time, value: Double(posY))
        }

        return keyframes
    }
}

// MARK: - Smart Crop (Saliency-Based)

extension ProjectState {

    /// Returns whether the crop was applied.
    func applySmartCrop(
        to clip: VideoClip, in projectId: UUID?, targetAspectRatio: CGFloat = 9.0 / 16.0, transactionId: UUID? = nil
    ) async -> Bool {
        guard currentProject?.id == projectId else { return false }
        let localTransactionId = transactionId ?? beginTransaction()
        defer { endTransaction(localTransactionId) }

        guard !shouldBlockOperation(transactionId: localTransactionId) else { return false }

        await MainActor.run {
            ServiceContainer.shared.toastManager.show("🎨 Analyzing attention flow...")
        }

        do {
            let saliencyService = ServiceContainer.shared.saliencyService

            let analysis = try await saliencyService.analyzeVideoForReframe(
                videoURL: clip.url,
                sampleInterval: 0.5
            )

            if analysis.isEmpty {
                await MainActor.run {
                    ServiceContainer.shared.toastManager.show("No saliency data found", type: .info)
                }
                return false
            }

            guard currentProject?.id == projectId, getClip(by: clip.id)?.url == clip.url else { return false }
            let sourceAspectRatio = await videoAspectRatio(for: clip.url)
            guard currentProject?.id == projectId else { return false }
            let keyframes = buildSmartCropKeyframes(
                from: analysis,
                targetAspectRatio: targetAspectRatio,
                sourceAspectRatio: sourceAspectRatio
            )
            guard applyKeyframesToClip(
                keyframes,
                clip: clip,
                projectId: projectId,
                outputAspectRatio: Double(targetAspectRatio),
                updateOutputAspectRatio: true,
                undoName: "Apply Vision Effects"
            ) else { return false }
            ServiceContainer.shared.toastManager.show("✅ Smart crop applied")
            return true

        } catch {
            AppLogger.project.error("Smart crop failed: \(error)")
            await MainActor.run {
                ServiceContainer.shared.toastManager.show("Smart crop failed", type: .error)
            }
            return false
        }
    }

    func buildSmartCropKeyframes(
        from analysis: [CMTime: SaliencyResult],
        targetAspectRatio: CGFloat,
        sourceAspectRatio: CGFloat
    ) -> KeyframeAnimation {
        var keyframes = KeyframeAnimation()
        let sortedTimes = analysis.keys.sorted { $0 < $1 }
        let sourceAspect = sourceAspectRatio > 0 ? sourceAspectRatio : 16.0 / 9.0
        let targetAspect = targetAspectRatio > 0 ? targetAspectRatio : 9.0 / 16.0
        let scale = max(sourceAspect / targetAspect, targetAspect / sourceAspect)

        for time in sortedTimes {
            guard let result = analysis[time] else { continue }

            let center = CGPoint(x: 0.5, y: 0.5)
            let attention = result.attentionPoint

            let safeMargin = 0.5 / scale
            let clampedX = max(safeMargin, min(1.0 - safeMargin, attention.x))
            let clampedY = 0.5

            let posX = targetAspect > sourceAspect ? 0 : scale * (center.x - clampedX)
            let posY = scale * (center.y - clampedY)

            keyframes.setKeyframe(property: .scale, at: time, value: scale)
            keyframes.setKeyframe(property: .positionX, at: time, value: posX)
            keyframes.setKeyframe(property: .positionY, at: time, value: posY)
        }

        return keyframes
    }

    private func videoAspectRatio(for url: URL) async -> CGFloat {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let size = try? await track.load(.naturalSize),
              let transform = try? await track.load(.preferredTransform),
              size.width > 0, size.height > 0
        else {
            return 16.0 / 9.0
        }
        let rotated = transform.b != 0 || transform.c != 0
        let width = rotated ? size.height : size.width
        let height = rotated ? size.width : size.height
        return width / height
    }
}

// MARK: - Auto-Zoom (Click Events)

extension ProjectState {

    func applyAutoZoom(to clip: VideoClip, transactionId: UUID? = nil) async {
        let localTransactionId = transactionId ?? beginTransaction()
        defer { endTransaction(localTransactionId) }
        let projectId = currentProject?.id

        guard !shouldBlockOperation(transactionId: localTransactionId) else { return }
        guard let clickDataURL = clip.clickDataURL else {
            await MainActor.run {
                ServiceContainer.shared.toastManager.show("Auto-Zoom works on screen recordings made in SaneVideo", type: .info)
            }
            return
        }

        await MainActor.run {
            ServiceContainer.shared.toastManager.show("🎯 Generating auto-zoom keyframes...")
        }

        defer {
            Task { @MainActor in self.isProcessing = false }
        }

        do {
            let data = try Data(contentsOf: clickDataURL)
            let decoder = JSONDecoder()
            let clicks = try decoder.decode([ClickSample].self, from: data)
            var cursorPath: [CursorSample] = []

            if let cursorDataURL = clip.cursorDataURL,
               FileManager.default.fileExists(atPath: cursorDataURL.path) {
                let cursorData = try Data(contentsOf: cursorDataURL)
                let cursorSamples = try decoder.decode([CursorSample].self, from: cursorData)
                if !cursorSamples.isEmpty {
                    let smoothedPath = CursorInterpolator().process(samples: cursorSamples, clicks: clicks)
                    cursorPath = smoothedPath
                }
            }

            guard !clicks.isEmpty else {
                await MainActor.run {
                    ServiceContainer.shared.toastManager.show(
                        "This recording has no clicks to zoom in on", type: .info)
                }
                return
            }

            let keyframes = AutoZoomService.generateAutoZoomKeyframes(
                from: clicks,
                clipDuration: clip.duration,
                cursorPath: cursorPath.isEmpty ? nil : cursorPath,
                config: .default
            )

            await MainActor.run {
                if self.applyKeyframesToClip(
                    keyframes, clip: clip, projectId: projectId, undoName: "Apply Auto-Zoom") {
                    let mode = cursorPath.isEmpty ? "click-guided" : "cursor-guided"
                    ServiceContainer.shared.toastManager.show("✅ Auto-zoom applied (\(clicks.count) clicks, \(mode))")
                }
            }

        } catch {
            AppLogger.project.error("Auto-zoom failed: \(error)")
            await MainActor.run {
                ServiceContainer.shared.toastManager.show(
                    "Failed to apply auto-zoom: \(error.localizedDescription)", type: .error)
            }
        }
    }
}

// MARK: - Transitions

extension ProjectState {

    func setClipTransition(clipId: UUID, transitionType: TransitionType, transactionId: UUID? = nil) {
        guard !shouldBlockOperation(transactionId: transactionId) else { return }
        guard var project = currentProject else { return }

        var timeline = project.timeline
        var clipFound = false

        for (trackIndex, track) in timeline.tracks.enumerated() {
            if let index = track.clips.firstIndex(where: { $0.id == clipId }) {
                if track.isLocked {
                    ServiceContainer.shared.toastManager.show("Track is locked", type: .error)
                    return
                }

                registerUndo("Set Transition")

                var mutableTrack = track
                if transitionType == .none {
                    mutableTrack.clips[index].transition = nil
                } else {
                    mutableTrack.clips[index].transition = VideoTransition(type: transitionType)
                }
                timeline.tracks[trackIndex] = mutableTrack
                clipFound = true
                break
            }
        }

        if clipFound {
            project.timeline = timeline
            currentProject = project
            saveProject(project)

            if transitionType == .none {
                ServiceContainer.shared.toastManager.show("Removed transition")
            } else {
                ServiceContainer.shared.toastManager.show(
                    "Added \(transitionType.displayName) transition")
            }
            AppLogger.project.info("Set transition \(transitionType.rawValue) for clip \(clipId)")
        }
    }
}

// MARK: - Shared Keyframe Helper

extension ProjectState {

    /// Apply keyframes to the clip and save. Returns false when the project changed, the clip is gone,
    /// or the track is locked. The output shape changes only when updateOutputAspectRatio is true.
    @discardableResult
    func applyKeyframesToClip(
        _ keyframes: KeyframeAnimation, clip: VideoClip, projectId: UUID? = nil,
        outputAspectRatio: Double? = nil, updateOutputAspectRatio: Bool = false, undoName: String
    ) -> Bool {
        guard let current = currentProject,
              projectId == nil || current.id == projectId else { return false }

        var project = current
        var timeline = project.timeline
        var foundClip = false

        for (trackIndex, track) in timeline.tracks.enumerated() {
            if let index = track.clips.firstIndex(where: { $0.id == clip.id }) {
                if track.isLocked {
                    ServiceContainer.shared.toastManager.show("Track is locked", type: .error)
                    return false
                }

                registerUndo(undoName)

                var mutableTrack = track
                mutableTrack.clips[index].keyframeAnimation = keyframes
                mutableTrack.clips[index].transform = .identity
                timeline.tracks[trackIndex] = mutableTrack
                foundClip = true
                break
            }
        }

        guard foundClip else { return false }
        project.timeline = timeline
        if updateOutputAspectRatio {
            project.outputAspectRatio = outputAspectRatio
        }
        currentProject = project
        saveProject(project)

        NotificationCenter.default.post(
            name: NSNotification.Name("ProjectEffectsChanged"),
            object: project
        )
        return true
    }
}
