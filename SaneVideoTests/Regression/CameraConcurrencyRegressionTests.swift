// Camera preview mirroring preference: fresh installs show an un-mirrored preview,
// and the user's choice persists under the key the preview reads.

import Foundation
@testable import SaneVideo
import Testing

@Suite("Camera Preview Mirroring")
@MainActor
struct CameraConcurrencyRegressionTests {
    @Test("Mirroring defaults off and persists under the preview's key")
    func mirroringPreferenceDefaultsOffAndPersists() {
        let key = CameraPreviewMirroring.appStorageKey
        let defaults = UserDefaults.standard
        let oldValue = defaults.object(forKey: key)
        defer {
            if let oldValue {
                defaults.set(oldValue, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }

        defaults.removeObject(forKey: key)
        let prefs = UserPreferences()

        #expect(!CameraPreviewMirroring.defaultIsMirrored)
        #expect(!prefs.mirrorCameraPreview, "Fresh installs should show a non-mirrored camera")

        prefs.mirrorCameraPreview = true
        #expect(defaults.bool(forKey: key))
    }
}

/// Setapp review, 22 Dec 2026: after the first recording the preview went dark, because the next session opened
/// the first camera in the list instead of the one picked in the Devices menu.
@Suite("Camera chosen in the Devices menu")
struct ChosenCameraTests {
    private func camera(_ id: String, suspended: Bool = false) -> CameraManager.CameraChoice {
        .init(id: id, isSuspended: suspended)
    }

    @Test("The next session opens the picked camera, not the first in the list")
    func picksChosenCamera() {
        let cameras = [camera("built-in"), camera("webcam")]
        #expect(CameraManager.cameraToOpen(from: cameras, chosenID: "webcam") == "webcam")
        #expect(CameraManager.cameraToOpen(from: cameras, chosenID: "built-in") == "built-in")
    }

    @Test("An unplugged or never picked camera falls back to the first one that works")
    func fallsBackToWorkingCamera() {
        #expect(CameraManager.cameraToOpen(from: [camera("built-in"), camera("webcam")], chosenID: "gone") == "built-in")
        #expect(CameraManager.cameraToOpen(from: [camera("built-in"), camera("webcam")], chosenID: nil) == "built-in")
        #expect(CameraManager.cameraToOpen(from: [], chosenID: "webcam") == nil)
    }

    @Test("A camera behind a closed lid is used only when there is no other")
    func skipsSuspendedCamera() {
        let closed = camera("built-in", suspended: true)
        #expect(CameraManager.cameraToOpen(from: [closed, camera("webcam")], chosenID: nil) == "webcam")
        #expect(CameraManager.cameraToOpen(from: [closed, camera("webcam")], chosenID: "built-in") == "webcam")
        #expect(CameraManager.cameraToOpen(from: [closed], chosenID: "built-in") == "built-in")
    }
}
