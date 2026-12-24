import Foundation
import Security

/// One-time removal of data left by features that no longer exist.
enum LegacyDataCleanup {
    private static let doneKey = "LegacyDataCleanup.v1"

    static func runOnce() {
        guard !TestEnvironment.suppressPermissionPrompts else { return }
        runOnce(defaults: .standard, fileManager: .default) { service in
            SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] as CFDictionary)
        }
    }

    // Callers with a sandbox must supply all three dependencies, including the Keychain operation.
    static func runOnce(defaults: UserDefaults, fileManager: FileManager, removeUploadKeys: (String) -> Void) {
        guard !defaults.bool(forKey: doneKey) else { return }

        let service = (Bundle.main.bundleIdentifier ?? "com.sanevideo.app") + ".apikeys"
        removeUploadKeys(service)

        // WhisperKit models (~1 GB); captions now use Apple's speech engine or Parakeet.
        if let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            try? fileManager.removeItem(at: support.appendingPathComponent("SaneVideo/WhisperKitModels", isDirectory: true))
        }

        for key in ["iCloudSyncEnabled", "TranscriptionEngine"] {
            defaults.removeObject(forKey: key)
        }
        defaults.set(true, forKey: doneKey)
    }
}
