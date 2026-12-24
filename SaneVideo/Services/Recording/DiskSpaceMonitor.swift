import Foundation

@MainActor
final class DiskSpaceMonitor {
    private let minDiskSpace: Int64 = 500 * 1024 * 1024 // 500MB
    /// nonisolated(unsafe) allows safe cancellation from deinit on any thread
    /// (Task.cancel() is thread-safe)
    nonisolated(unsafe) private var monitoringTask: Task<Void, Never>?

    /// Callback triggered when disk space is critically low or check fails.
    /// Called on a background queue.
    var onLowDiskSpace: (@Sendable (Error) -> Void)?

    deinit {
        monitoringTask?.cancel()
    }

    func start() {
        stop()
        let forcedLow = TestEnvironment.lowDiskAfter.map { ContinuousClock.now + .seconds($0) }
        monitoringTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self = self else { return }
                if let forcedLow, ContinuousClock.now >= forcedLow {
                    self.onLowDiskSpace?(AppError.diskSpaceLow)
                    return
                }
                self.check()

                try? await Task.sleep(nanoseconds: 10_000_000_000)
            }
        }
    }

    func stop() {
        monitoringTask?.cancel()
        monitoringTask = nil
    }

    // Thread-safe - no state access, can be called from any context
    nonisolated func verifyDiskSpace() throws {
        guard let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first else {
            throw AppError.recordingEngineError("Cannot find Movies directory")
        }
        try verifyDiskSpace(in: movies)
    }

    // RecordingEngine creates Movies/SaneVideo/Recordings after countdown.
    // On first run, measure its closest existing parent without creating it.
    // Follow existing links so a redirected recording folder checks its own disk.
    nonisolated func verifyDiskSpace(
        in movies: URL,
        availableBytes: (URL) throws -> Int64 = { directory in
            let values = try directory.resourceValues(forKeys: [
                .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey
            ])
            if let important = values.volumeAvailableCapacityForImportantUsage { return important }
            if let available = values.volumeAvailableCapacity { return Int64(available) }
            throw CocoaError(.fileReadUnknown)
        }
    ) throws {
        do {
            let app = movies.appendingPathComponent("SaneVideo", isDirectory: true)
            var directory = movies.deletingLastPathComponent()
            for folder in [movies, app, app.appendingPathComponent("Recordings", isDirectory: true)] {
                do {
                    _ = try FileManager.default.attributesOfItem(atPath: folder.path)
                } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                    break
                }
                let resolved = folder.resolvingSymlinksInPath()
                guard try resolved.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
                    throw AppError.recordingEngineError("The recording destination is not a folder.")
                }
                directory = resolved
            }
            if try availableBytes(directory) < minDiskSpace {
                throw AppError.diskSpaceLow
            }
        } catch let error as AppError {
            throw error
        } catch {
            AppLogger.recording.error("Failed to check disk space: \(error.localizedDescription)")
            throw AppError.recordingEngineError("Failed to check disk space: \(error.localizedDescription)")
        }
    }

    private func check() {
        Task.detached(priority: .utility) { [weak self] in
            guard let self = self else { return }
            do {
                try self.verifyDiskSpace()
            } catch {
                await MainActor.run {
                    AppLogger.recording.error("DiskSpaceMonitor: Low disk space detected: \(error.localizedDescription)")
                    self.onLowDiskSpace?(error)
                }
            }
        }
    }
}
