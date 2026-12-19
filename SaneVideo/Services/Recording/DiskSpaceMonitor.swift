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
                    self.onLowDiskSpace?(AppError.recordingEngineError("Insufficient disk space (forced by a test)."))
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
        guard let moviesDir = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first else { return }

        do {
            let values = try moviesDir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            if let available = values.volumeAvailableCapacityForImportantUsage, available < minDiskSpace {
                throw AppError.recordingEngineError("Insufficient disk space. Please free up at least \(ByteCountFormatter.string(fromByteCount: minDiskSpace, countStyle: .file)).")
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
