import Foundation

/// Left-rail editor states an automation run can activate deterministically.
/// Raw values are the accepted `AUTOMATION_RAIL_STATE` / `-automation_rail_state` values.
enum AutomationRailState: String, CaseIterable {
    case transcript
    case thumbnail
    case voiceover
    case shorts

    /// The in-app notification that activates this rail state.
    /// Must match the names observed by SidebarView / MainContentView / GlobalSheetModifier.
    /// Note: `ShowSidebarTranscript` is automation-only — no UI control posts it (the
    /// Transcript rail item selects the tab directly); the others mirror notifications
    /// the matching Create rail buttons post when clicked.
    var notificationName: Notification.Name {
        switch self {
        case .transcript:
            Notification.Name("ShowSidebarTranscript")
        case .thumbnail:
            Notification.Name("GenerateThumbnail")
        case .voiceover:
            Notification.Name("GenerateVoiceover")
        case .shorts:
            Notification.Name("ShowRepurposingSheet")
        }
    }
}

enum TestEnvironment {
    private static let sourceFileProjectRoot: String = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0 ..< 4 {
            url.deleteLastPathComponent()
        }
        return url.path
    }()

    private static var env: [String: String] {
        ProcessInfo.processInfo.environment
    }

    static var isUITesting: Bool {
        let args = ProcessInfo.processInfo.arguments
        return args.contains("-uitesting") || args.contains("-ui_testing")
            || UserDefaults.standard.bool(forKey: "ui_testing") || env["UI_TESTING"] != nil
    }

    static var isTesting: Bool {
        let args = ProcessInfo.processInfo.arguments
        return isUITesting
            || args.contains("-XCTest") || args.contains("-xctest")
            || env["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil
    }

    /// True when automation should never trigger camera/mic/screen permission prompts.
    static var suppressPermissionPrompts: Bool {
        isTesting || env["SANEAPPS_PERMISSIONLESS_AUTOMATION"] == "1"
    }

    /// Photo and test runs set this: the camera and microphone then never start, whatever is pressed.
    static var blocksCapture: Bool {
        blocksCapture(in: env)
    }

    static func blocksCapture(in environment: [String: String]) -> Bool {
        environment["SANEVIDEO_NO_CAPTURE"] == "1"
    }

    #if DEBUG
        /// Seconds a made-up camera takes to stop. It has no input, so no real camera is opened.
        static var madeUpCameraStopSeconds: Double? {
            env["SANEVIDEO_MADE_UP_CAMERA_STOP_SECONDS"].flatMap(Double.init)
        }
    #endif

    /// True only for explicit opt-in hardware test runs.
    static var allowsHardwareIntegration: Bool {
        env["SANEVIDEO_ENABLE_HARDWARE_TESTS"] == "1"
    }

    /// True if the app should jump directly into the editor for testing
    static var shouldOpenEditor: Bool {
        shouldOpenEditor(
            arguments: ProcessInfo.processInfo.arguments,
            userDefaults: .standard,
            environment: env
        )
    }

    static func shouldOpenEditor(
        arguments: [String],
        userDefaults: UserDefaults,
        environment: [String: String]
    ) -> Bool {
        arguments.contains("-open_editor")
            || userDefaults.bool(forKey: "open_editor")
            || environment["OPEN_EDITOR"] == "1"
            || environment["SANEVIDEO_OPEN_EDITOR"] == "1"
            || explicitAssetURL(arguments: arguments, environment: environment) != nil
            || bootstrapProjectURL(in: environment) != nil
            || automationExportURL(in: environment) != nil
            || automationRailState(arguments: arguments, environment: environment) != nil
    }

    static var bootstrapProjectURL: URL? {
        bootstrapProjectURL(in: env)
    }

    static func bootstrapProjectURL(in environment: [String: String]) -> URL? {
        guard let rawPath = environment["TEST_PROJECT_PATH"] ?? environment["OPEN_PROJECT_PATH"] else {
            return nil
        }

        let path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else {
            return nil
        }

        return URL(fileURLWithPath: path)
    }

    static var shouldBuildCommentaryReelAutomatically: Bool {
        env["AUTOMATION_BUILD_COMMENTARY_REEL"] == "1" || automationExportURL != nil
    }

    static var automationTranscriptURL: URL? {
        automationTranscriptURL(
            arguments: ProcessInfo.processInfo.arguments,
            environment: env
        )
    }

    static func automationTranscriptURL(in environment: [String: String]) -> URL? {
        automationTranscriptURL(arguments: [], environment: environment)
    }

    static func automationTranscriptURL(
        arguments: [String],
        environment: [String: String]
    ) -> URL? {
        guard let rawPath = argumentValue(
            for: ["-automation_transcript_path", "--automation-transcript-path"],
            in: arguments
        ) ?? environment["AUTOMATION_TRANSCRIPT_PATH"] else {
            return nil
        }

        let path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else {
            return nil
        }

        return URL(fileURLWithPath: path)
    }

    static var shouldRefineAutomationCaptions: Bool {
        env["AUTOMATION_REFINE_CAPTIONS"] == "1"
    }

    static var shouldQuitAfterAutomation: Bool {
        env["AUTOMATION_QUIT_AFTER_EXPORT"] == "1"
    }

    static var automationExportURL: URL? {
        automationExportURL(in: env)
    }

    static func automationExportURL(in environment: [String: String]) -> URL? {
        guard let rawPath = environment["AUTOMATION_EXPORT_PATH"] else {
            return nil
        }

        let path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else {
            return nil
        }

        return URL(fileURLWithPath: path)
    }

    /// Left-rail state automation should activate after the editor bootstrap settles.
    static var automationRailState: AutomationRailState? {
        automationRailState(
            arguments: ProcessInfo.processInfo.arguments,
            environment: env
        )
    }

    static func automationRailState(in environment: [String: String]) -> AutomationRailState? {
        automationRailState(arguments: [], environment: environment)
    }

    static func automationRailState(
        arguments: [String],
        environment: [String: String]
    ) -> AutomationRailState? {
        // SANEVIDEO_AUTOMATION_RAIL_STATE exists because the shared launch tooling
        // forwards SANEVIDEO_-prefixed variables through LaunchServices.
        guard let rawValue = argumentValue(
            for: ["-automation_rail_state", "--automation-rail-state"],
            in: arguments
        ) ?? environment["AUTOMATION_RAIL_STATE"]
            ?? environment["SANEVIDEO_AUTOMATION_RAIL_STATE"]
        else {
            return nil
        }

        return AutomationRailState(
            rawValue: rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        )
    }

    /// Prioritizes persistent Tests/Assets over transient /tmp.
    static var mockAssetURL: URL {
        if let explicitURL = explicitAssetURL(
            arguments: ProcessInfo.processInfo.arguments,
            environment: env
        ) {
            return explicitURL
        }

        let filename = ProcessInfo.processInfo.environment["TEST_ASSET_NAME"] ?? "test_video.mp4"

        // Automated tests set PROJECT_DIR.
        if let envPath = ProcessInfo.processInfo.environment["PROJECT_DIR"] {
            let path = envPath + "/Tests/Assets/" + filename
            if FileManager.default.fileExists(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }

        // The source-file-derived repo root works under xcodebuild and tests.
        let sourceRootAssetPath = sourceFileProjectRoot + "/Tests/Assets/" + filename
        if FileManager.default.fileExists(atPath: sourceRootAssetPath) {
            return URL(fileURLWithPath: sourceRootAssetPath)
        }

        // Works when run from the project root in Terminal.
        let localPath = FileManager.default.currentDirectoryPath + "/Tests/Assets/" + filename
        if FileManager.default.fileExists(atPath: localPath) {
            return URL(fileURLWithPath: localPath)
        }

        // Walk up from the app bundle looking for project.yml.
        let possibleRoots = [
            FileManager.default.currentDirectoryPath,
            sourceFileProjectRoot,
            FileManager.default.homeDirectoryForCurrentUser.path + "/SaneVideo",
            Bundle.main.bundlePath + "/../../../.." // From .app bundle
        ]

        for root in possibleRoots {
            let projectYml = root + "/project.yml"
            if FileManager.default.fileExists(atPath: projectYml) {
                let assetPath = root + "/Tests/Assets/" + filename
                if FileManager.default.fileExists(atPath: assetPath) {
                    return URL(fileURLWithPath: assetPath)
                }
            }
        }

        // Last resort: a temp folder.
        let tmpPath = "/tmp/SaneVideo/" + filename
        return URL(fileURLWithPath: tmpPath)
    }

    static func explicitAssetURL(
        arguments: [String],
        environment: [String: String]
    ) -> URL? {
        guard let rawPath = argumentValue(
            for: ["-test_asset_path", "--test-asset-path"],
            in: arguments
        ) ?? environment["TEST_ASSET_PATH"] else {
            return nil
        }

        let path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else {
            return nil
        }

        return URL(fileURLWithPath: path)
    }

    private static func argumentValue(for names: Set<String>, in arguments: [String]) -> String? {
        for (index, argument) in arguments.enumerated() {
            if names.contains(argument), arguments.indices.contains(index + 1) {
                return arguments[index + 1]
            }

            for name in names {
                let prefix = "\(name)="
                if argument.hasPrefix(prefix) {
                    return String(argument.dropFirst(prefix.count))
                }
            }
        }

        return nil
    }

    static func testAsset(named name: String) -> URL {
        let url = mockAssetURL
        let directory = url.deletingLastPathComponent()
        return directory.appendingPathComponent(name)
    }

    static func logState() {
        if isUITesting {
            NSLog(
                "🧪 [TestEnvironment] UI Testing Mode ACTIVE (PID: \(ProcessInfo.processInfo.processIdentifier))"
            )
        }
        if shouldOpenEditor {
            NSLog("🧪 [TestEnvironment] Jump-to-Editor Mode ACTIVE")
        }
        if let projectURL = bootstrapProjectURL {
            NSLog("🧪 [TestEnvironment] Bootstrap project: \(projectURL.path)")
        }
        if let exportURL = automationExportURL {
            NSLog("🧪 [TestEnvironment] Automation export: \(exportURL.path)")
        }
        if let railState = automationRailState {
            NSLog("🧪 [TestEnvironment] Automation rail state: \(railState.rawValue)")
        }
    }
}
