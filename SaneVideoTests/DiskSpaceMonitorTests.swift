import Foundation
@testable import SaneVideo
import Testing

@Suite("Disk Space Monitor Tests")
struct DiskSpaceMonitorTests {
    @Test("Pre-flight disk check passes on the test machine from a background task")
    @MainActor
    func verifyDiskSpaceRunsOffMainActor() async {
        let monitor = DiskSpaceMonitor()

        let passed = await Task.detached {
            (try? monitor.verifyDiskSpace()) != nil
        }.value

        #expect(passed)
    }

    @Test("A first recording checks the home volume without creating Movies or bypassing the minimum")
    @MainActor
    func firstRecordingChecksHomeVolume() throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: home) }
        let movies = home.appendingPathComponent("Movies", isDirectory: true)
        let monitor = DiskSpaceMonitor()
        let minimum: Int64 = 500 * 1024 * 1024
        var observed: URL?
        try monitor.verifyDiskSpace(in: movies) { directory in
            observed = directory
            return minimum
        }
        #expect(observed?.path == home.path)
        #expect(throws: AppError.self) {
            try monitor.verifyDiskSpace(in: movies) { _ in minimum - 1 }
        }
        #expect(!files.fileExists(atPath: movies.path))
    }

    @Test("A relocated recording folder checks the destination volume and rejects broken paths")
    @MainActor
    func recordingDestinationIsRespected() throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let movies = home.appendingPathComponent("Movies", isDirectory: true)
        let app = movies.appendingPathComponent("SaneVideo", isDirectory: true)
        let recordings = app.appendingPathComponent("Recordings", isDirectory: true)
        let target = home.appendingPathComponent("Workspace", isDirectory: true)
        try files.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: home) }
        try files.createDirectory(at: app, withIntermediateDirectories: true)
        try files.createDirectory(at: target, withIntermediateDirectories: false)
        try files.createSymbolicLink(at: recordings, withDestinationURL: target)
        let monitor = DiskSpaceMonitor()
        var observed: URL?
        try monitor.verifyDiskSpace(in: movies) { directory in
            observed = directory
            return .max
        }
        #expect(observed?.path == target.resolvingSymlinksInPath().path)
        try files.removeItem(at: target)
        #expect(throws: AppError.self) {
            try monitor.verifyDiskSpace(in: movies) { _ in .max }
        }
        try files.removeItem(at: recordings)
        try Data([1]).write(to: recordings, options: .withoutOverwriting)
        #expect(throws: AppError.self) {
            try monitor.verifyDiskSpace(in: movies) { _ in .max }
        }
        #expect(try Data(contentsOf: recordings) == Data([1]))
    }
}
