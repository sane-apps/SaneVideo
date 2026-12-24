import Foundation

/// Every export that is running, whichever screen started it: video, GIF, Shorts and voiceover.
/// Quit asks first while there is one, and stops them cleanly if the person quits anyway.
@MainActor
final class ExportActivity {
    static let shared = ExportActivity()

    private var cancels: [UUID: @Sendable () -> Void] = [:]

    var isRunning: Bool { !cancels.isEmpty }

    /// Runs an export that writes to a temporary file, and moves it to `outputURL` only when it is complete.
    /// The folder the person looks in never holds half a file.
    nonisolated static func run<Result: Sendable>(
        savingTo outputURL: URL, _ export: @escaping @Sendable (URL) async throws -> Result
    ) async throws -> Result {
        try await track {
            let partial = FileManager.default.temporaryDirectory
                .appendingPathComponent("\(UUID().uuidString).\(outputURL.pathExtension)")
            defer { try? FileManager.default.removeItem(at: partial) }
            let result = try await export(partial)
            try Task.checkCancellation()
            if FileManager.default.fileExists(atPath: outputURL.path) {
                _ = try FileManager.default.replaceItemAt(outputURL, withItemAt: partial)
            } else {
                try FileManager.default.moveItem(at: partial, to: outputURL)
            }
            return result
        }
    }

    nonisolated static func track<Result: Sendable>(
        _ export: @escaping @Sendable () async throws -> Result
    ) async throws -> Result {
        let work = Task { try await export() }
        let id = UUID()
        await shared.add(id) { work.cancel() }
        let result = await withTaskCancellationHandler { await work.result } onCancel: { work.cancel() }
        await shared.remove(id)
        return try result.get()
    }

    private func add(_ id: UUID, cancel: @escaping @Sendable () -> Void) { cancels[id] = cancel }
    private func remove(_ id: UUID) { cancels[id] = nil }

    /// Stops every export and gives them a moment to remove their temporary files.
    func cancelAll(within limit: Duration = .seconds(3)) async {
        cancels.values.forEach { $0() }
        let deadline = ContinuousClock.now + limit
        while isRunning, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }
}
