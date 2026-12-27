import AppKit
import AVFoundation
import os
#if !APP_STORE && !SETAPP
    import Sparkle
#endif
import SaneUI
import SwiftUI

@main
struct SaneVideoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @State private var appState = ServiceContainer.shared.appState
    #if SETAPP
        /// Setapp handles payment: no checkout, licence key or trial in this build.
        @State private var licenseService = LicenseService(appName: "SaneVideo", purchaseBackend: .setapp)
    #else
        @State private var licenseService = LicenseService(
            appName: "SaneVideo",
            checkoutURL: LicenseService.directCheckoutURL(appSlug: "sanevideo"),
            proTrial: .init(storageKeyPrefix: "sanevideo.pro_trial")
        )
    #endif
    @AppStorage("hasSeenWelcome") private var hasSeenWelcome = false
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // The photo tour starts here as a first launch, to walk the real welcome.
        if ProcessInfo.processInfo.environment["SANEVIDEO_FIRST_LAUNCH"] == "1" {
            UserDefaults.standard.removeObject(forKey: "hasSeenWelcome")
        }
        OpenSourceRelease.activate()
    }

    #if !APP_STORE && !SETAPP
        @State private var updaterService = ServiceContainer.shared.updaterService
    #endif

    var body: some Scene {
        WindowGroup(MainWindowScenePolicy.title, id: MainWindowScenePolicy.sceneID) {
            Group {
                if !hasSeenWelcome {
                    // In-window welcome, not a sheet: a sheet disables the window close button.
                    WelcomeGateView(
                        appName: "SaneVideo",
                        appIcon: "play.tv",
                        freeFeatures: [
                            (icon: "film", text: "Record your screen or camera, then trim and edit"),
                            (icon: "wand.and.rays", text: "Make captions, Shorts, and thumbnails on your Mac"),
                            (icon: "bolt", text: "Use every export preset, template, and polish tool")
                        ],
                        proFeatures: OpenSourceRelease.welcomeSupportFeatures,
                        freeTierTitle: OpenSourceRelease.welcomeIncludedTitle,
                        freeTierPrice: OpenSourceRelease.welcomeIncludedPrice,
                        proTierTitleOverride: OpenSourceRelease.welcomeSupportTitle,
                        proTierPriceOverride: OpenSourceRelease.welcomeSupportPrice,
                        permissionConfig: welcomePermissionConfig,
                        licenseService: licenseService,
                        donationURL: OpenSourceRelease.donationURL,
                        // Every tool unlocks at launch, so "just bought" must not close the welcome.
                        autoDismissOnPro: false,
                        onComplete: {
                            hasSeenWelcome = true
                            MainWindowChrome.keepOpenThroughDismiss()
                        }
                    )
                    .preferredColorScheme(.dark)
                    // The welcome paints the whole window; without this macOS draws a grey strip over its top.
                    .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
                } else {
                    MainContentView()
                        .environment(licenseService)
                        .environment(appState)
                        .environment(ServiceContainer.shared.errorPresenter)
                        .preferredColorScheme(.dark)
                        .onChange(of: scenePhase) { _, newPhase in
                            if newPhase == .background || newPhase == .inactive {
                                appState.saveCurrentState()
                            }
                        }
                }
            }
            .background(MainWindowOpenRegistrar())
            .background(MainWindowCaptureView())
            // One brand accent everywhere, instead of the Mac's own accent color mixing in.
            .tint(Theme.Colors.accent)
            .onAppear {
                licenseService.checkCachedLicense()
                NSLog("🚀 SaneVideoApp: main window onAppear")
                applyMainWindowChrome()

                if MainWindowActionStorage.shared.shouldSuppressAutomaticRestore {
                    NSLog("🚀 SaneVideoApp: closing auto-restored window after user close")
                    AppQuit.request()
                    return
                }

                // Force .editing mode for automation launches after the window is available.
                if TestEnvironment.shouldOpenEditor {
                    NSLog("🚀 SaneVideoApp: Forcing .editing mode from onAppear")
                    appState.appMode = .editing
                    Task { await appState.bootstrapEditorForTesting() }
                }
            }
            .onChange(of: hasSeenWelcome) { _, _ in
                applyMainWindowChrome()
            }
            .onChange(of: licenseService.hasExpiredProTrial) { _, _ in
                applyMainWindowChrome()
            }
        }
        .defaultSize(
            width: MainWindowLayoutPolicy.size(
                showingWelcome: !hasSeenWelcome,
                showingLicenseGate: licenseService.hasExpiredProTrial
            ).width,
            height: MainWindowLayoutPolicy.size(
                showingWelcome: !hasSeenWelcome,
                showingLicenseGate: licenseService.hasExpiredProTrial
            ).height
        )
        .windowResizability(.automatic)
        .windowToolbarStyle(.unifiedCompact(showsTitle: false))

        Settings {
            SettingsView()
                .environment(licenseService)
        }

        .commands {
            #if !APP_STORE && !SETAPP
                CommandGroup(after: .appInfo) {
                    Button(String(localized: "menu.app.check_updates", defaultValue: "Check for Updates...")) {
                        updaterService.checkForUpdates()
                    }
                    .disabled(!updaterService.canCheckForUpdates)
                    .accessibilityIdentifier("menu.app.check_updates")
                }
            #endif

            CommandGroup(replacing: .newItem) {
                Button(String(localized: "menu.file.new_recording", defaultValue: "New Recording")) {
                    appState.performProjectCommand {
                        appState.startNewRecording()
                    }
                }
                .disabled(!appState.projectCommandsEnabled)
                .keyboardShortcut("n", modifiers: [.command])
                .accessibilityIdentifier("menu.file.new_recording")

                // No key equivalent: the global Option-Command-R hotkey already toggles recording.
                Button(appState.recordingState.isRecording ? "Stop Recording (⌥⌘R)" : "Start Recording (⌥⌘R)") {
                    appState.toggleRecording()
                }
                .accessibilityIdentifier("menu.file.toggle_recording")
            }

            CommandGroup(after: .importExport) {
                Button(String(localized: "menu.file.open_project", defaultValue: "Show Projects")) {
                    appState.performProjectCommand {
                        NotificationCenter.default.post(
                            name: NSNotification.Name("ShowSidebarProjects"), object: nil
                        )
                    }
                }
                .disabled(!appState.projectCommandsEnabled)
                .keyboardShortcut("o", modifiers: [.command])
                .accessibilityIdentifier("menu.file.show_projects")

                Button(String(localized: "menu.file.import_video", defaultValue: "Import Video...")) {
                    appState.performProjectCommand {
                        appState.importVideo()
                    }
                }
                .disabled(!appState.projectCommandsEnabled)
                .keyboardShortcut("i", modifiers: [.command])
                .accessibilityIdentifier("menu.file.import_video")
            }

            CommandGroup(after: .sidebar) {
                Button(String(localized: "menu.view.toggle_sidebar", defaultValue: "Toggle Sidebar")) {
                    appState.performProjectCommand {
                        NotificationCenter.default.post(name: NSNotification.Name("ToggleSidebar"), object: nil)
                    }
                }
                .disabled(!appState.projectCommandsEnabled)
                .keyboardShortcut("s", modifiers: [.command, .option])
                .accessibilityIdentifier("menu.view.toggle_sidebar")

                Button(String(localized: "menu.view.toggle_inspector", defaultValue: "Toggle Inspector")) {
                    appState.performProjectCommand {
                        NotificationCenter.default.post(name: NSNotification.Name("ToggleInspector"), object: nil)
                    }
                }
                .disabled(!appState.projectCommandsEnabled)
                .keyboardShortcut("i", modifiers: [.command, .option])
                .accessibilityIdentifier("menu.view.toggle_inspector")
            }
            // Arrow and D shortcuts live in EditorLayoutView's .onKeyPress(), because menus use arrow keys for navigation.

            CommandGroup(after: .undoRedo) {
                Divider()

                Button(String(localized: "menu.edit.magic_fix", defaultValue: "Clean Up Selected Clip")) {
                    appState.performProjectCommand {
                        NotificationCenter.default.post(name: NSNotification.Name("TriggerMagicFix"), object: nil)
                    }
                }
                .disabled(!appState.projectCommandsEnabled)
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .accessibilityIdentifier("menu.edit.magic_fix")

                Button(String(localized: "menu.edit.magic_fix_all", defaultValue: "Clean Up All Clips")) {
                    appState.performProjectCommand {
                        NotificationCenter.default.post(
                            name: NSNotification.Name("TriggerMagicFixAll"), object: nil
                        )
                    }
                }
                .disabled(!appState.projectCommandsEnabled)
                .accessibilityIdentifier("menu.edit.magic_fix_all")

                Divider()

                Button(
                    String(
                        localized: "menu.edit.generate_all_captions", defaultValue: "Generate All Captions"
                    )
                ) {
                    appState.performProjectCommand {
                        NotificationCenter.default.post(
                            name: NSNotification.Name("GenerateAllCaptions"), object: nil
                        )
                    }
                }
                .disabled(!appState.projectCommandsEnabled)
                .accessibilityIdentifier("menu.edit.generate_all_captions")

                Button(String(localized: "menu.edit.clean_all_audio", defaultValue: "Clean All Audio")) {
                    appState.performProjectCommand {
                        NotificationCenter.default.post(name: NSNotification.Name("CleanAllAudio"), object: nil)
                    }
                }
                .disabled(!appState.projectCommandsEnabled)
                .accessibilityIdentifier("menu.edit.clean_all_audio")
            }

            CommandGroup(replacing: .saveItem) {
                Button(String(localized: "menu.file.save_project", defaultValue: "Save Project")) {
                    appState.performProjectCommand {
                        if let project = appState.projectState.currentProject {
                            appState.projectState.saveProject(project)
                        }
                    }
                }
                .disabled(!appState.projectCommandsEnabled)
                .keyboardShortcut("s", modifiers: [.command])
                .accessibilityIdentifier("menu.file.save_project")

                Button(String(localized: "menu.file.rename_project", defaultValue: "Rename Project...")) {
                    appState.performProjectCommand {
                        NotificationCenter.default.post(
                            name: NSNotification.Name("ShowRenameProjectDialog"), object: nil
                        )
                    }
                }
                .disabled(!appState.projectCommandsEnabled)
                .accessibilityIdentifier("menu.file.rename_project")
            }

            CommandGroup(after: .importExport) {
                Button(String(localized: "menu.file.export_video", defaultValue: "Export Video...")) {
                    appState.performProjectCommand {
                        appState.showExportSheet = true
                    }
                }
                .disabled(!appState.projectCommandsEnabled)
                .keyboardShortcut("e", modifiers: [.command])
                .accessibilityIdentifier("menu.file.export_video")

                Button(String(localized: "menu.file.teleprompter_script", defaultValue: "Teleprompter Script...")) {
                    appState.performProjectCommand {
                        appState.openTeleprompterScript()
                    }
                }
                .disabled(!appState.projectCommandsEnabled)
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .accessibilityIdentifier("menu.file.teleprompter_script")

                Button(String(localized: "menu.view.teleprompter", defaultValue: "Toggle Teleprompter")) {
                    appState.performProjectCommand {
                        appState.toggleTeleprompter()
                    }
                }
                .disabled(!appState.projectCommandsEnabled)
                .accessibilityIdentifier("menu.view.teleprompter")

                Divider()

                Button(String(localized: "menu.file.export_gif", defaultValue: "Export as GIF...")) {
                    appState.performProjectCommand {
                        NotificationCenter.default.post(name: NSNotification.Name("ExportAsGIF"), object: nil)
                    }
                }
                .disabled(!appState.projectCommandsEnabled)
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .accessibilityIdentifier("menu.file.export_gif")

                Button(
                    String(
                        localized: "menu.file.export_transcript", defaultValue: "Export Transcript (PDF)..."
                    )
                ) {
                    appState.performProjectCommand {
                        NotificationCenter.default.post(
                            name: NSNotification.Name("ExportTranscriptPDF"), object: nil
                        )
                    }
                }
                .disabled(!appState.projectCommandsEnabled)
                .keyboardShortcut("t", modifiers: [.command, .option])
                .accessibilityIdentifier("menu.file.export_transcript")

                Divider()

                Button(
                    String(localized: "menu.file.generate_thumbnail", defaultValue: "Make Thumbnail...")
                ) {
                    appState.performProjectCommand {
                        NotificationCenter.default.post(
                            name: NSNotification.Name("GenerateThumbnail"), object: nil
                        )
                    }
                }
                .disabled(!appState.projectCommandsEnabled)
                .keyboardShortcut("t", modifiers: [.command])
                .accessibilityIdentifier("menu.file.generate_thumbnail")

                Button(
                    String(localized: "menu.file.generate_voiceover", defaultValue: "Generate Voiceover")
                ) {
                    appState.performProjectCommand {
                        NotificationCenter.default.post(
                            name: NSNotification.Name("GenerateVoiceover"), object: nil
                        )
                    }
                }
                .disabled(!appState.projectCommandsEnabled)
                .accessibilityIdentifier("menu.file.generate_voiceover")

                Button(
                    String(localized: "menu.file.create_shorts", defaultValue: "Create Shorts...")
                ) {
                    appState.performProjectCommand {
                        NotificationCenter.default.post(
                            name: NSNotification.Name("ShowRepurposingSheet"), object: nil
                        )
                    }
                }
                .disabled(!appState.projectCommandsEnabled)
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .accessibilityIdentifier("menu.file.create_shorts")

                Divider()

                Button(String(localized: "menu.file.share", defaultValue: "Share...")) {
                    appState.performProjectCommand {
                        NotificationCenter.default.post(name: NSNotification.Name("ShareProject"), object: nil)
                    }
                }
                .disabled(!appState.projectCommandsEnabled)
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .accessibilityIdentifier("menu.file.share")
            }

            CommandGroup(replacing: .help) {
                Button(String(localized: "menu.help.shortcuts", defaultValue: "Keyboard Shortcuts")) {
                    appState.performProjectCommand {
                        NotificationCenter.default.post(
                            name: NSNotification.Name("ShowKeyboardShortcuts"), object: nil
                        )
                    }
                }
                .disabled(!appState.projectCommandsEnabled)
                .keyboardShortcut("?", modifiers: [.command])
                .accessibilityIdentifier("menu.help.shortcuts")

                Button(String(localized: "menu.help.sane_video_help", defaultValue: "SaneVideo Help")) {
                    appState.performProjectCommand {
                        NotificationCenter.default.post(
                            name: NSNotification.Name("ShowKeyboardShortcuts"), object: nil
                        )
                    }
                }
                .disabled(!appState.projectCommandsEnabled)
            }
        }
    }

    private var welcomePermissionConfig: WelcomeGatePermissionConfig {
        let permissions = ServiceContainer.shared.permissionManager

        return WelcomeGatePermissionConfig(
            title: "Set Up Recording",
            sections: [
                .init(
                    title: "Screen Recording",
                    bullets: [
                        ("rectangle.on.rectangle.fill", "Record a display or a single app window for walkthroughs and demos."),
                        ("lock.shield.fill", "macOS controls this permission. Your video stays on this Mac unless you choose to share it."),
                        ("arrow.clockwise", "If you grant access in System Settings, quit and reopen SaneVideo before your first screen recording.")
                    ],
                    grantedMessage: "Screen Recording is enabled. You can record a window or display.",
                    actionLabel: "Enable Screen Recording",
                    actionHint: "SaneVideo asks macOS for permission and opens the right Settings pane if needed.",
                    initiallyGranted: permissions.screenRecordingStatus == .granted,
                    refreshGranted: {
                        permissions.checkScreenRecordingPermission()
                        return permissions.screenRecordingStatus == .granted
                    },
                    action: {
                        permissions.requestScreenRecordingPermission()
                    }
                ),
                .init(
                    title: "Camera & Microphone",
                    bullets: [
                        ("camera.fill", "Use the camera when you want a face-to-camera recording or picture-in-picture."),
                        ("mic.fill", "Use the microphone when you want narration. You can record screen-only demos without either."),
                        ("hand.tap.fill", "SaneVideo asks only when you choose a recording mode that needs these inputs.")
                    ],
                    grantedMessage: "Camera and microphone are enabled for narrated recordings.",
                    actionLabel: "Enable Camera & Microphone",
                    actionHint: "You can skip this for screen-only demos and enable it later from the recording screen.",
                    initiallyGranted: permissions.cameraStatus == .granted && permissions.microphoneStatus == .granted,
                    refreshGranted: {
                        permissions.checkCameraPermission()
                        permissions.checkMicrophonePermission()
                        return permissions.cameraStatus == .granted && permissions.microphoneStatus == .granted
                    },
                    action: {
                        Task {
                            _ = await permissions.requestCameraPermission()
                            _ = await permissions.requestMicrophonePermission()
                        }
                    }
                )
            ]
        )
    }

    private func applyMainWindowChrome() {
        MainWindowChrome.apply(
            showingWelcome: !hasSeenWelcome && !licenseService.hasExpiredProTrial,
            showingLicenseGate: licenseService.hasExpiredProTrial
        )
    }
}

enum MainWindowScenePolicy {
    static let sceneID = "main-window"
    static let title = "SaneVideo"
    static let allowsMultipleWindows = false
}

enum MainWindowLayoutPolicy {
    static let welcomeSize = WelcomeGateLayoutPolicy.frameSize(appSlug: "sanevideo")
    static let licenseSize = LicenseGateLayoutPolicy.frameSize
    static let editorSize = CGSize(
        width: AppConstants.defaultWindowWidth,
        height: AppConstants.defaultWindowHeight
    )

    static func size(showingWelcome: Bool, showingLicenseGate: Bool) -> CGSize {
        if showingLicenseGate { return licenseSize }
        if showingWelcome { return welcomeSize }
        return editorSize
    }

    static func shouldHugContent(showingWelcome: Bool, showingLicenseGate: Bool) -> Bool {
        showingWelcome || showingLicenseGate
    }

    static func centeredFrame(size: CGSize, on screen: NSScreen?) -> NSRect {
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: size.width, height: size.height)
        return NSRect(
            x: visible.midX - size.width / 2,
            y: visible.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
    }
}

@MainActor
enum MainWindowChrome {
    static func apply(showingWelcome: Bool, showingLicenseGate: Bool) {
        MainWindowActionStorage.shared.showingWelcome = showingWelcome
        MainWindowActionStorage.shared.showingLicenseGate = showingLicenseGate
        let window = MainWindowActionStorage.shared.mainWindow
            ?? NSApplication.shared.windows.first(where: { $0.canBecomeMain && !$0.isSheet })
        guard let window else { return }
        apply(to: window, showingWelcome: showingWelcome, showingLicenseGate: showingLicenseGate)
        DispatchQueue.main.async {
            apply(to: window, showingWelcome: showingWelcome, showingLicenseGate: showingLicenseGate)
        }
    }

    static func apply(to window: NSWindow, showingWelcome: Bool, showingLicenseGate: Bool) {
        window.titlebarAppearsTransparent = true
        window.backgroundColor = NSColor(red: 0.08, green: 0.10, blue: 0.18, alpha: 1.0)
        window.isOpaque = true
        MainWindowChrome.enableCloseButton(on: window)

        guard showingWelcome || showingLicenseGate else {
            window.isRestorable = true
            window.minSize = NSSize(width: EditorPanels.minimumEditorWidth, height: 600)
            window.maxSize = NSSize(
                width: CGFloat.greatestFiniteMagnitude,
                height: CGFloat.greatestFiniteMagnitude
            )
            let editor = MainWindowLayoutPolicy.editorSize
            if window.frame.width < EditorPanels.minimumEditorWidth || window.frame.height < 800 {
                let frame = MainWindowLayoutPolicy.centeredFrame(
                    size: editor,
                    on: window.screen ?? NSScreen.main
                )
                window.setFrame(frame, display: true)
            }
            return
        }
        let size = MainWindowLayoutPolicy.size(
            showingWelcome: showingWelcome,
            showingLicenseGate: showingLicenseGate
        )
        window.isRestorable = false
        window.setFrameAutosaveName("")
        let currentContent = window.contentView?.frame.size ?? .zero
        if abs(currentContent.width - size.width) > 8 || abs(currentContent.height - size.height) > 8 {
            window.setContentSize(size)
        }
        let fitted = window.frame.size
        window.minSize = fitted
        window.maxSize = fitted
        let frame = MainWindowLayoutPolicy.centeredFrame(size: fitted, on: window.screen ?? NSScreen.main)
        if abs(window.frame.origin.x - frame.origin.x) > 8 ||
            abs(window.frame.origin.y - frame.origin.y) > 8 {
            window.setFrame(frame, display: true)
        }
    }

    /// The shared welcome dismisses itself right after it reports it is done. SwiftUI closes a window on
    /// dismiss only if the window can be closed, and closing this one quits the app. The change of screen
    /// that follows calls `apply`, which makes the window closable again.
    static func keepOpenThroughDismiss() {
        MainWindowActionStorage.shared.mainWindow?.styleMask.remove(.closable)
    }

    static func enableCloseButton(on window: NSWindow) {
        window.styleMask.insert(.closable)
        window.standardWindowButton(.closeButton)?.isHidden = false
        window.standardWindowButton(.closeButton)?.isEnabled = true
    }
}

enum WelcomeSheetResidue {
    @discardableResult
    static func purge(defaults: UserDefaults = .standard) -> Int {
        let staleKeys = defaults.dictionaryRepresentation().keys.filter { key in
            key.contains("SheetPresentationModifier") &&
                (key.contains("WelcomeView") || key.contains("WelcomeGateView"))
        }
        staleKeys.forEach { defaults.removeObject(forKey: $0) }
        return staleKeys.count
    }
}

enum MainWindowClosePolicy {
    static let reopenSuppressionInterval: TimeInterval = 0.75

    static func isRestoreSuppressed(
        lastUserCloseAt: Date?,
        now: Date = Date(),
        isRecording: Bool,
        isExporting: Bool
    ) -> Bool {
        guard let lastUserCloseAt else { return false }
        guard now.timeIntervalSince(lastUserCloseAt) < reopenSuppressionInterval else { return false }
        return !isRecording && !isExporting
    }
}

enum MainWindowReopenPolicy {
    static func shouldShowMainWindow(
        hasVisibleWindows: Bool,
        lastUserCloseAt: Date? = nil,
        now: Date = Date(),
        isRecording: Bool = false,
        isExporting: Bool = false
    ) -> Bool {
        guard !hasVisibleWindows else { return false }
        if MainWindowClosePolicy.isRestoreSuppressed(
            lastUserCloseAt: lastUserCloseAt,
            now: now,
            isRecording: isRecording,
            isExporting: isExporting
        ) {
            return false
        }
        return true
    }
}

@MainActor
final class MainWindowActionStorage {
    static let shared = MainWindowActionStorage()

    var openWindow: ((String) -> Void)?
    weak var mainWindow: NSWindow?
    var lastUserCloseAt: Date?
    var showingWelcome = false
    var showingLicenseGate = false

    var shouldSuppressAutomaticRestore: Bool {
        MainWindowClosePolicy.isRestoreSuppressed(
            lastUserCloseAt: lastUserCloseAt,
            isRecording: ServiceContainer.shared.appState.recordingState.isRecording,
            isExporting: ExportActivity.shared.isRunning
        )
    }

    func markUserClosedMainWindow() {
        lastUserCloseAt = Date()
    }

    func capture(_ action: OpenWindowAction) {
        openWindow = { id in
            action(id: id)
        }
    }

    func captureMainWindow(_ window: NSWindow?) {
        guard let window, window.canBecomeMain, !window.isSheet else { return }
        mainWindow = window
    }

    func showMainWindow() {
        if shouldSuppressAutomaticRestore {
            return
        }

        let window = mainWindow ?? NSApp.windows.first(where: {
            $0.canBecomeMain &&
                $0.contentView != nil &&
                ($0.identifier?.rawValue.contains(MainWindowScenePolicy.sceneID) == true ||
                    $0.title.contains(MainWindowScenePolicy.title) ||
                    $0.title.isEmpty)
        })

        if let window {
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.makeKeyAndOrderFront(nil)
            mainWindow = window
        } else if !shouldSuppressAutomaticRestore {
            openWindow?(MainWindowScenePolicy.sceneID)
        }

        NSApp.activate(ignoringOtherApps: true)
    }
}

private struct MainWindowOpenRegistrar: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .onAppear {
                MainWindowActionStorage.shared.capture(openWindow)
                ServiceContainer.shared.appState.windowManager.registerMainWindowOpener {
                    if MainWindowActionStorage.shared.shouldSuppressAutomaticRestore {
                        return
                    }
                    openWindow(id: MainWindowScenePolicy.sceneID)
                }
            }
    }
}

private struct MainWindowCaptureView: NSViewRepresentable {
    func makeNSView(context _: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            MainWindowActionStorage.shared.captureMainWindow(view.window)
            MainWindowCloseObserver.shared.attach(to: view.window)
            if let window = view.window {
                MainWindowChrome.enableCloseButton(on: window)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context _: Context) {
        DispatchQueue.main.async {
            MainWindowActionStorage.shared.captureMainWindow(nsView.window)
            MainWindowCloseObserver.shared.attach(to: nsView.window)
            if let window = nsView.window {
                window.styleMask.insert(.closable)
                window.standardWindowButton(.closeButton)?.isHidden = false
                window.standardWindowButton(.closeButton)?.isEnabled = true
            }
        }
    }
}

@MainActor
final class MainWindowCloseObserver {
    static let shared = MainWindowCloseObserver()

    private var tokens: [ObjectIdentifier: NSObjectProtocol] = [:]

    func attach(to window: NSWindow?) {
        guard let window, window.canBecomeMain, !window.isSheet else { return }
        let id = ObjectIdentifier(window)
        guard tokens[id] == nil else { return }
        tokens[id] = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { notification in
            guard let closed = notification.object as? NSWindow else { return }
            Task { @MainActor in
                MainWindowCloseObserver.shared.handleClose(closed)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            MainWindowChrome.enableCloseButton(on: window)
        }
    }

    private func handleClose(_ window: NSWindow) {
        guard isMainAppWindow(window) else { return }
        MainWindowActionStorage.shared.markUserClosedMainWindow()
        let shouldQuit = AppLifecyclePolicy.shouldTerminateAfterLastWindowClosed(
            isRecording: ServiceContainer.shared.appState.recordingState.isRecording,
            isExporting: ExportActivity.shared.isRunning,
            isTesting: TestEnvironment.isTesting
        )
        if shouldQuit {
            AppQuit.request()
        }
    }

    private func isMainAppWindow(_ window: NSWindow) -> Bool {
        if window === MainWindowActionStorage.shared.mainWindow {
            return true
        }
        if window.identifier?.rawValue.contains(MainWindowScenePolicy.sceneID) == true {
            return true
        }
        return window.title.contains(MainWindowScenePolicy.title)
    }
}

enum AppLifecyclePolicy {
    static func shouldTerminateAfterLastWindowClosed(
        isRecording: Bool,
        isExporting: Bool,
        isMainWindowHiddenForRecording: Bool = false,
        isTesting: Bool = false
    ) -> Bool {
        // Screen-share / toggle flags must not keep the app alive. Those flags
        // can stick true and make close reopen the window forever. The hidden-window
        // flag is different: restoreMainWindow always clears it.
        !isTesting && !isRecording && !isExporting && !isMainWindowHiddenForRecording
    }
}

/// Quits from a fresh run-loop turn. `terminate` waits for the cleanup in `applicationShouldTerminate`, which
/// needs the main queue; called from a main-actor task it would hold that queue itself and never return.
@MainActor
enum AppQuit {
    static func request(_ quit: @escaping @MainActor @Sendable () -> Void = { NSApp.terminate(nil) },
                        delegate: AppDelegate? = nil) {
        let owner = delegate ?? AppDelegate.active
        guard owner?.terminationInProgress != true else { return }
        let generation = owner?.terminationGeneration
        schedule {
            guard owner?.terminationInProgress != true, owner?.terminationGeneration == generation else { return }
            quit()
        }
    }

    fileprivate static func schedule(_ quit: @escaping @MainActor @Sendable () -> Void) {
        RunLoop.main.perform(inModes: [.common]) {
            MainActor.assumeIsolated { quit() }
        }
    }
}

/// macOS refuses Quit while a sheet is open unless the sheet says otherwise.
@MainActor
enum SheetQuitPolicy {
    private static var observer: (any NSObjectProtocol)?

    static func install() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: NSWindow.willBeginSheetNotification, object: nil, queue: .main
        ) { note in
            nonisolated(unsafe) let window = note.object as? NSWindow
            // The sheet is attached to its window just after this notification.
            DispatchQueue.main.async {
                window?.sheets.forEach { $0.preventsApplicationTerminationWhenModal = false }
            }
        }
    }
}

// MARK: - App Delegate

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate {
    // SwiftUI installs a delegate proxy, so NSApp.delegate may not be our adaptor.
    fileprivate static weak var active: AppDelegate?
    fileprivate private(set) var terminationInProgress = false
    // A canceled save must not revive a request queued before that save.
    fileprivate private(set) var terminationGeneration = 0
    private var retryingQuit = false
    private var confirmingExport = false

    // Sparkle can run an app-modal alert inside a main-queue callback. A nested
    // terminateLater would wait for cleanup on the very queue that alert holds.
    func deferModalQuit(_ sender: NSApplication, retry: @escaping @MainActor @Sendable () -> Void) -> Bool {
        guard let modal = sender.modalWindow, modal.sheetParent == nil else { return false }
        guard !terminationInProgress, !confirmingExport, !retryingQuit else { return true }
        let generation = terminationGeneration
        retryingQuit = true
        if let panel = modal as? NSSavePanel {
            panel.cancel(nil)
        } else {
            sender.abortModal()
        }
        DispatchQueue.main.async { [self] in
            retryAfterModalClose(modal, generation: generation, remainingChecks: 50, retry: retry)
        }
        return true
    }

    private func retryAfterModalClose(_ closing: NSWindow, generation: Int, remainingChecks: Int,
                                      retry: @escaping @MainActor @Sendable () -> Void) {
        AppQuit.schedule { [self] in
            guard generation == terminationGeneration, !terminationInProgress else { return }
            // Common modes include the alert's own loop. Give that loop up to
            // 50 short delays to unwind, but never dismiss a different alert.
            if NSApp.modalWindow === closing, remainingChecks > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(10)) { [self] in
                    retryAfterModalClose(closing, generation: generation, remainingChecks: remainingChecks - 1, retry: retry)
                }
                return
            }
            defer { retryingQuit = false }
            guard NSApp.modalWindow == nil else { return }
            retry()
        }
    }

    /// Every panel is drawn dark with white text. Following a Mac set to Light turned macOS's own labels black
    /// on those dark panels, and white buttons white on white sheets, so every window stays dark.
    static func keepDark() {
        NSApp.appearance = NSAppearance(named: .darkAqua)
    }

    func applicationDidFinishLaunching(_: Notification) {
        Self.active = self
        Self.keepDark()
        SheetQuitPolicy.install()
        guard !TestEnvironment.isTesting else { return }
        WelcomeSheetResidue.purge()
        LegacyDataCleanup.runOnce()

        ServiceContainer.shared.globalHotkeyManager.start()
        ServiceContainer.shared.appState.updateHotkeys()

        // Touch LogManager early so it captures startup logs.
        _ = ServiceContainer.shared.logManager

        ServiceContainer.shared.crashReporter.start()

        Task { @MainActor in
            _ = ServiceContainer.shared.memoryManager // Initialize to start memory pressure observer
        }

        // Media age and size do not prove it is disposable. Saved projects may
        // reference enhanced audio and small recordings, so startup preserves them.

        // Camera, microphone and speech models start only when the user asks for them.

        SetappIntegration.showReleaseNotesIfNeeded()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool {
        guard !terminationInProgress else { return false }
        return AppLifecyclePolicy.shouldTerminateAfterLastWindowClosed(
            isRecording: ServiceContainer.shared.appState.recordingState.isRecording,
            isExporting: ExportActivity.shared.isRunning,
            isMainWindowHiddenForRecording: ServiceContainer.shared.appState.windowManager.isMainWindowHiddenForRecording,
            isTesting: TestEnvironment.isTesting
        )
    }

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if MainWindowReopenPolicy.shouldShowMainWindow(
            hasVisibleWindows: flag,
            lastUserCloseAt: MainWindowActionStorage.shared.lastUserCloseAt,
            isRecording: ServiceContainer.shared.appState.recordingState.isRecording,
            isExporting: ExportActivity.shared.isRunning
        ) {
            MainWindowActionStorage.shared.showMainWindow()
            ServiceContainer.shared.appState.windowManager.restoreMainWindow()
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminationInProgress else { return .terminateLater }
        if confirmingExport || deferModalQuit(sender, retry: { NSApp.terminate(nil) }) {
            return .terminateCancel
        }
        let container = ServiceContainer.shared
        if ExportActivity.shared.isRunning {
            confirmingExport = true
            defer { confirmingExport = false }
            guard Self.confirmStoppingExport() else { return .terminateCancel }
        }
        return beginTermination {
            await ExportActivity.shared.cancelAll()
            await container.appState.finishRecordingBeforeQuit()
            if container.appState.recordingSaveFailed, container.errorPresenter.activeError != nil {
                container.appState.recordingSaveFailed = false
                return false
            }
            container.appState.windowManager.cleanupAllWindows()
            container.appState.saveCurrentState()
            await container.appState.projectState.finishSaving()
            let mic = container.audioService
            mic.stop()
            if await !Self.released(container.cameraService, micInUse: { mic.isRunning }) {
                AppLogger.general.error("Camera or microphone did not stop within 2s; exiting")
                exit(0)
            }
            return true
        } reply: { sender.reply(toApplicationShouldTerminate: $0) }
    }

    func beginTermination(cleanup: @escaping @MainActor () async -> Bool,
                          reply: @escaping @MainActor (Bool) -> Void) -> NSApplication.TerminateReply {
        guard !terminationInProgress else { return .terminateLater }
        terminationInProgress = true
        terminationGeneration += 1
        retryingQuit = false
        Task { @MainActor in
            let finished = await cleanup()
            if !finished { terminationInProgress = false }
            reply(finished)
        }
        return .terminateLater
    }

    private static func confirmStoppingExport() -> Bool {
        let alert = NSAlert()
        alert.messageText = String(localized: "quit.export.title", defaultValue: "An export is still running")
        alert.informativeText = String(
            localized: "quit.export.message", defaultValue: "If you quit now, the export stops and no file is saved.")
        alert.addButton(withTitle: String(localized: "quit.export.keep", defaultValue: "Keep Exporting"))
        alert.addButton(withTitle: String(localized: "quit.export.quit", defaultValue: "Quit"))
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// AVFoundation stops capture sessions on the main thread during terminate, and macOS can hold that up for
    /// many seconds while it loads its camera effects. Stop them first, off the main thread. `false` means one
    /// still hangs at the limit; the saved state is on disk by then, so the app can exit. Waits for the service
    /// to let go: a session that is still being stopped already says it is not running.
    static func released(
        _ camera: CameraServiceProtocol, micInUse: () -> Bool = { false }, within limit: Duration = .seconds(2)
    ) async -> Bool {
        camera.stop()
        let deadline = ContinuousClock.now + limit
        while camera.session != nil || micInUse() {
            if ContinuousClock.now >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }
}
