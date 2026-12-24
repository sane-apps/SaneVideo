// Camera preview mirroring preference: fresh installs show an un-mirrored preview,
// and the user's choice persists under the key the preview reads.

import Foundation
@testable import SaneVideo
import Testing

@Suite("Camera Preview Mirroring")
@MainActor
struct CameraConcurrencyRegressionTests {
    @Test("Mirroring defaults off and persists under the preview's key")
    func mirroringPreferenceDefaultsOffAndPersists() throws {
        let key = CameraPreviewMirroring.appStorageKey
        let suiteName = "CameraPreviewTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let prefs = UserPreferences(cameraDefaults: defaults)

        #expect(!CameraPreviewMirroring.defaultIsMirrored)
        #expect(!prefs.mirrorCameraPreview, "Fresh installs should show a non-mirrored camera")

        prefs.mirrorCameraPreview = true
        #expect(defaults.bool(forKey: key))
    }
}
