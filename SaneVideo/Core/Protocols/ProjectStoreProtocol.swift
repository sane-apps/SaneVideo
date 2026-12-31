import Foundation

/// @mockable
protocol ProjectStoreProtocol: AnyObject, Sendable {
    func loadProjects() async throws -> [VideoProject]

    func saveProject(_ project: VideoProject) async throws

    func deleteProject(_ project: VideoProject) async throws

    /// Get recent projects (sorted by modification date)
    func recentProjects(limit: Int) async throws -> [VideoProject]

    /// Get the file URL for a given project (if using file-based storage)
    func fileURL(for project: VideoProject) -> URL

    /// Projects used to decide whether deleting a file is safe.
    /// Returns nil when any project file that could reference the file cannot be inspected.
    @MainActor func projectsForFileSafetyCheck(knownProjects: [VideoProject]) -> [VideoProject]?
}

extension ProjectStoreProtocol {
    @MainActor func projectsForFileSafetyCheck(knownProjects: [VideoProject]) -> [VideoProject]? {
        knownProjects
    }
}
