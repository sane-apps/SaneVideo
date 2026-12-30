import AVFoundation
import Foundation
import SaneUI
@testable import SaneVideo
import SwiftUI
import Testing

@Suite("App Integration Tests")
struct AppIntegrationTests {
    @Test("Preset changes keep their label and only picker changes select Manual")
    @MainActor
    func presetAndPickerChanges() {
        final class Model {
            var settings = SaneExportSettings()
            var preset: ExportPreset?
        }
        let model = Model()
        let view = ExportConfigurationView(
            exportSettings: Binding(get: { model.settings }, set: { model.settings = $0 }),
            selectedPreset: Binding(get: { model.preset }, set: { model.preset = $0 }),
            estimateFileSize: { "" }
        )
        view.applyPreset(.youtube4K)
        #expect(model.preset == .youtube4K)
        #expect(model.settings.codec == .hevc)
        #expect(model.settings.resolution == .uhd4K)
        view.manualSelection(\.resolution).wrappedValue = .hd1080
        #expect(model.preset == .custom)
        view.applyPreset(.youtube1080)
        #expect(model.preset == .youtube1080)
        view.manualSelection(\.codec).wrappedValue = .hevc
        #expect(model.preset == .custom)
    }

    @Suite(.serialized)
    @MainActor
    struct ModalQuitTests {
        @MainActor
        private final class SlowSave {
            var calls = 0
            var replies: [Bool] = []
            var released = false
            var succeeds = true
            var requests = 0

            func start(_ delegate: AppDelegate) {
                _ = delegate.beginTermination {
                    self.calls += 1
                    for _ in 0..<100 where !self.released {
                        try? await Task.sleep(for: .milliseconds(10))
                    }
                    return self.succeeds
                } reply: { self.replies.append($0) }
            }

            func finish() async {
                released = true
                for _ in 0..<100 where replies.isEmpty {
                    try? await Task.sleep(for: .milliseconds(10))
                }
            }
        }

        // AppKit can animate NSAlert back to full opacity. The delegate needs a
        // real non-save modal window, without the alert chrome or its animation.
        private func modalFixture() -> NSPanel {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 8, height: 8),
                                styleMask: .borderless, backing: .buffered, defer: false)
            panel.animationBehavior = .none
            panel.hasShadow = false
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.ignoresMouseEvents = true
            panel.alphaValue = 0
            print("Modal fixture window \(panel.windowNumber)")
            return panel
        }

        @Test("A second Quit before the modal retry owns the only pending save")
        func secondQuitBeforeRetry() async {
            let delegate = AppDelegate()
            let save = SlowSave()
            let alert = modalFixture()
            do {
                let session = NSApp.beginModalSession(for: alert)
                defer {
                    NSApp.endModalSession(session)
                    alert.orderOut(nil)
                }
                #expect(delegate.deferModalQuit(NSApp) { save.requests += 1 })
            }
            save.start(delegate)
            try? await Task.sleep(for: .milliseconds(150))
            #expect(save.requests == 0)
            await save.finish()
            #expect(save.calls == 1)
            #expect(save.replies == [true])
        }

        @Test("Quit during or after modal retry must not start another save", arguments: [true, false])
        func secondQuitDuringRetry(synchronous: Bool) async {
            let delegate = AppDelegate()
            let save = SlowSave()
            let alert = modalFixture()
            do {
                let session = NSApp.beginModalSession(for: alert)
                defer {
                    NSApp.endModalSession(session)
                    alert.orderOut(nil)
                }
                #expect(delegate.deferModalQuit(NSApp) {
                    save.start(delegate)
                    if synchronous { save.start(delegate) }
                })
            }
            for _ in 0..<100 where save.calls == 0 { try? await Task.sleep(for: .milliseconds(10)) }
            #expect(save.calls == 1)
            if !synchronous { save.start(delegate) }
            await save.finish()
            #expect(save.calls == 1)
            #expect(save.replies == [true])
        }

        @Test("Plain double Quit runs one slow cleanup")
        func doubleQuit() async {
            let save = SlowSave()
            let delegate = AppDelegate()
            save.start(delegate)
            await Task.yield()
            save.start(delegate)
            await save.finish()
            #expect(save.calls == 1)
            #expect(save.replies == [true])
        }

        @Test("Window close scheduled before Quit yields to the pending cleanup")
        func closeThenQuit() async {
            let save = SlowSave()
            let delegate = AppDelegate()
            AppQuit.request({ save.requests += 1 }, delegate: delegate)
            save.start(delegate)
            try? await Task.sleep(for: .milliseconds(100))
            #expect(save.requests == 0)
            await save.finish()
            #expect(save.replies == [true])
        }

        @Test("A canceled save permits a later Quit but not a stale queued request")
        func saveFailureThenQuit() async {
            let delegate = AppDelegate()
            let failure = SlowSave()
            failure.succeeds = false
            failure.start(delegate)
            await failure.finish()
            #expect(failure.replies == [false])
            let retry = SlowSave()
            retry.start(delegate)
            await retry.finish()
            #expect(retry.replies == [true])
        }

        @Test("A quit nested in a main-queue alert retries only after the modal loop returns")
        func quitDuringModalAlert() async {
            await checkRetry(fromRunLoop: false)
        }

        @Test("A quit nested in a run-loop alert retries exactly once after the alert returns")
        func quitDuringRunLoopAlert() async {
            await checkRetry(fromRunLoop: true)
        }

        @Test("Quit survives an extra modal loop turn while the aborted alert is closing")
        func quitDuringAlertTeardown() async {
            await checkRetry(fromRunLoop: true, turnDuringTeardown: true)
        }

        @Test("A second alert stays open and does not inherit the first alert's Quit")
        func quitDoesNotDismissSecondAlert() async {
            let delegate = AppDelegate()
            let first = modalFixture()
            let second = modalFixture()
            var retries = 0
            do {
                let session = NSApp.beginModalSession(for: first)
                defer {
                    NSApp.endModalSession(session)
                    first.orderOut(nil)
                }
                #expect(delegate.deferModalQuit(NSApp) { retries += 1 })
            }
            do {
                let next = NSApp.beginModalSession(for: second)
                defer {
                    NSApp.endModalSession(next)
                    second.orderOut(nil)
                }
                try? await Task.sleep(for: .milliseconds(100))
                #expect(NSApp.modalWindow === second)
                #expect(NSApp.runModalSession(next) == .continue)
            }
            try? await Task.sleep(for: .milliseconds(50))
            #expect(retries == 0)
        }

        private func checkRetry(fromRunLoop: Bool, turnDuringTeardown: Bool = false) async {
            @MainActor final class Probe {
                var retries = 0
                var timedOut = false
            }
            let probe = Probe()
            let showAlert: @MainActor @Sendable () -> Void = {
                let delegate = AppDelegate()
                let alert = NSAlert()
                alert.messageText = "Fixture update check"
                let window = alert.window
                window.animationBehavior = .none
                window.alphaValue = 0
                defer { window.orderOut(nil) }
                RunLoop.main.perform(inModes: [.modalPanel]) {
                    MainActor.assumeIsolated {
                        guard NSApp.modalWindow === window else { return }
                        print("Retry alert window \(window.windowNumber)")
                        let deferred = delegate.deferModalQuit(NSApp) {
                            #expect(NSApp.modalWindow == nil)
                            probe.retries += 1
                        }
                        #expect(deferred)
                        if turnDuringTeardown {
                            for _ in 0..<5 where NSApp.modalWindow === window {
                                _ = RunLoop.current.run(mode: .modalPanel, before: Date(timeIntervalSinceNow: 0.01))
                            }
                        }
                    }
                }
                // Bound the nested loop even if a regression prevents the retry.
                let timer = Timer(timeInterval: 2, repeats: false) { _ in
                    MainActor.assumeIsolated {
                        probe.timedOut = true
                        if NSApp.modalWindow === window { NSApp.abortModal() }
                    }
                }
                RunLoop.main.add(timer, forMode: .modalPanel)
                let result = alert.runModal()
                timer.invalidate()
                #expect(result == .abort)
            }
            if fromRunLoop {
                RunLoop.main.perform { MainActor.assumeIsolated { showAlert() } }
            } else {
                DispatchQueue.main.async(execute: showAlert)
            }
            for _ in 0..<100 where probe.retries == 0 && !probe.timedOut {
                try? await Task.sleep(for: .milliseconds(30))
            }
            #expect(!probe.timedOut)
            #expect(probe.retries == 1)
        }
    }

    @Test("SharedRecordingControls reserves more width for recording state")
    func sharedRecordingControls_RecordingStateWidth() {
        let idleWidth = SharedRecordingControls.minimumBarWidth(
            buttonSize: .medium,
            includePauseControl: false,
            showTimer: false,
            showGalleryTarget: false
        )
        let recordingWidth = SharedRecordingControls.minimumBarWidth(
            buttonSize: .medium,
            includePauseControl: true,
            showTimer: true,
            showGalleryTarget: false
        )

        #expect(recordingWidth > idleWidth, "Recording state should reserve extra room for pause and timer")
        #expect(recordingWidth >= 520, "Recording state should reserve enough width for the full floating control strip")
    }

    @Test("App quits after last window close when idle")
    func appLifecyclePolicy_IdleWindowCloseQuits() {
        #expect(
            AppLifecyclePolicy.shouldTerminateAfterLastWindowClosed(
                isRecording: false,
                isExporting: false,
                isTesting: false
            )
        )
    }

    @Test(
        "App stays alive after the last window closes while recording, exporting or under test",
        arguments: [(true, false, false), (false, true, false), (false, false, true)]
    )
    func appLifecyclePolicy_ActiveWorkKeepsAppAlive(isRecording: Bool, isExporting: Bool, isTesting: Bool) {
        #expect(
            !AppLifecyclePolicy.shouldTerminateAfterLastWindowClosed(
                isRecording: isRecording,
                isExporting: isExporting,
                isTesting: isTesting
            )
        )
    }

    /// Closing the window asks to quit from a main-actor task. The quit then waits for cleanup that runs on
    /// the main queue, so it must start outside that task. `false` shows the hang this guards against.
    @Test("Quit leaves the main queue free for the cleanup it waits for", arguments: [true, false])
    @MainActor
    func appQuit_LetsCleanupRun(throughAppQuit: Bool) async {
        let cleanupRan: Bool = await withCheckedContinuation { done in
            let quit: @MainActor @Sendable () -> Void = {
                nonisolated(unsafe) var ran = false
                DispatchQueue.main.async { ran = true }
                let deadline = Date().addingTimeInterval(1)
                while !ran, Date() < deadline { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
                done.resume(returning: ran)
            }
            DispatchQueue.main.async { throughAppQuit ? AppQuit.request(quit) : quit() }
        }
        #expect(cleanupRan == throughAppQuit)
    }

    @Test("Sheets show everything when the window has room, and still fit the smallest window", arguments: [
        (700.0, 900.0, 700.0), // all of it fits
        (1400.0, 900.0, 840.0), // as tall as the window allows, then scrolls
        (700.0, 600.0, 540.0), // smallest window, still inside it
        (300.0, 900.0, 520.0), // short sheets keep their size
        (700.0, 0.0, 520.0) // window not known yet
    ])
    func sheetHeightFollowsTheWindow(content: Double, window: Double, expected: Double) {
        // #expect calls a CGFloat and a Double unequal even when both are 700, so compare like with like.
        let height = Double(SheetSizePolicy.height(content: content, minHeight: 520, windowHeight: window))
        #expect(height == expected)
    }

    @Test("On a Mac set to Light, every window stays dark, so white text is never on a white sheet")
    @MainActor
    func windowsStayDarkOnALightMac() {
        let before = NSApp.appearance
        // A choice saved by an older version, which had a Theme picker, is ignored.
        let saved = UserDefaults.standard.object(forKey: "AppTheme")
        UserDefaults.standard.set("Light", forKey: "AppTheme")
        defer {
            NSApp.appearance = before
            UserDefaults.standard.set(saved, forKey: "AppTheme")
        }
        func newWindowLook() -> NSAppearance.Name? {
            let window = NSWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            return window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
        }
        NSApp.appearance = NSAppearance(named: .aqua)
        #expect(newWindowLook() == .aqua)
        AppDelegate.keepDark()
        #expect(newWindowLook() == .darkAqua)
    }

    @Test("Photo and test runs can block the camera and microphone")
    func captureCanBeBlocked() {
        #expect(TestEnvironment.blocksCapture(in: ["SANEVIDEO_NO_CAPTURE": "1"]))
        #expect(!TestEnvironment.blocksCapture(in: [:]))
    }

    @Test("Welcome and license windows hug their content instead of the editor frame")
    func mainWindowLayoutPolicy_WelcomeAndLicenseHugContent() {
        let welcome = MainWindowLayoutPolicy.size(showingWelcome: true, showingLicenseGate: false)
        let license = MainWindowLayoutPolicy.size(showingWelcome: false, showingLicenseGate: true)
        let editor = MainWindowLayoutPolicy.size(showingWelcome: false, showingLicenseGate: false)
        #expect(welcome == MainWindowLayoutPolicy.welcomeSize)
        #expect(license == MainWindowLayoutPolicy.licenseSize)
        #expect(editor == MainWindowLayoutPolicy.editorSize)
        #expect(welcome.width < editor.width)
        #expect(welcome.height < editor.height)
        #expect(MainWindowLayoutPolicy.shouldHugContent(showingWelcome: true, showingLicenseGate: false))
        #expect(MainWindowLayoutPolicy.shouldHugContent(showingWelcome: false, showingLicenseGate: true))
        #expect(!MainWindowLayoutPolicy.shouldHugContent(showingWelcome: false, showingLicenseGate: false))
        let frame = MainWindowLayoutPolicy.centeredFrame(
            size: welcome,
            on: nil
        )
        #expect(frame.size == welcome)
    }

    @Test("Toolbar Export label keeps its full width when the toolbar offers less")
    @MainActor
    func exportToolbarLabel_DoesNotTruncate() {
        let host = NSHostingController(rootView: ExportToolbarLabel())
        let full = host.sizeThatFits(in: CGSize(width: 1000, height: 100)).width
        let squeezed = host.sizeThatFits(in: CGSize(width: 30, height: 100)).width
        #expect(full > 40)
        #expect(squeezed == full)
    }

    @Test("Only one side panel stays open when both do not fit, and it comes back when they do")
    func editorPanels_FoldToFit() {
        var panels = EditorPanels()
        panels.fit(width: 1400)
        #expect(!panels.sidebarCollapsed && !panels.inspectorCollapsed)
        panels.fit(width: EditorPanels.minimumEditorWidth)
        #expect(panels.sidebarCollapsed && !panels.inspectorCollapsed)

        // Opening the folded list folds the other panel instead of pushing it off the window.
        panels.sidebarCollapsed = false
        panels.opened(.sidebar, width: EditorPanels.minimumEditorWidth)
        #expect(!panels.sidebarCollapsed && panels.inspectorCollapsed)

        panels.fit(width: 1400)
        #expect(!panels.sidebarCollapsed && !panels.inspectorCollapsed)

        // A panel the user folded stays folded in a wide window.
        panels.inspectorCollapsed = true
        panels.fit(width: EditorPanels.minimumEditorWidth)
        panels.fit(width: 1400)
        #expect(panels.inspectorCollapsed && !panels.sidebarCollapsed)
    }

    @Test("Timeline controls fit the width the editor keeps for them")
    @MainActor
    func timelineControls_FitCenterMinimum() {
        let controls = TimelineControls(
            zoomLevel: .constant(1),
            showLogs: .constant(false),
            magicOptions: .constant(MagicFixOptions()),
            selectedClip: VideoClip(url: URL(fileURLWithPath: "/dev/null"), duration: CMTime(seconds: 5, preferredTimescale: 600)),
            playbackState: PlaybackState(),
            projectState: ProjectState(projectStore: MockProjectStore()),
            onSplit: {}
        )
        .environment(AppState())
        let needed = NSHostingController(rootView: controls).sizeThatFits(in: CGSize(width: 1, height: 100)).width
        #expect(needed > 400)
        #expect(needed <= EditorPanels.centerMinimumWidth, "controls need \(needed) points")
        #expect(EditorPanels.bothFit(width: MainWindowLayoutPolicy.editorSize.width))
    }

    @Test("Project name and Export keep their full width when the toolbar squeezes them")
    @MainActor
    func toolbarProjectTitle_DoesNotTruncate() {
        let host = NSHostingController(rootView: ProjectTitleButton(name: "Quarterly Numbers"))
        let full = host.sizeThatFits(in: CGSize(width: 1000, height: 100)).width
        #expect(full > 100)
        #expect(host.sizeThatFits(in: CGSize(width: 30, height: 100)).width == full)
    }

    @Test("The preview clears the panel fold handles")
    @MainActor
    func preview_ClearsFoldHandles() {
        let area = CGSize(width: EditorPanels.centerMinimumWidth, height: 300)
        for size in [area, CGSize(width: 790, height: 620)] {
            let video = VideoSizeCalculator.calculateVideoSize(availableSize: size)
            #expect((size.width - video.width) / 2 > CollapseButton.width)
            #expect(video.height < size.height)
        }
    }

    @Test("Undo and redo show once, in the timeline bar, and drive the window's undo manager")
    @MainActor
    func undoRedo_OneSetThatWorks() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0 ..< 3 { root.deleteLastPathComponent() }
        func source(_ path: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent("SaneVideo/Views/\(path)"), encoding: .utf8)
        }
        let window = try source("MainContentView.swift")
        let bar = try source("TimelineControls.swift")
        #expect(!window.contains("arrow.uturn"))
        for needle in ["toolbar.undo", "toolbar.redo", "undoManager?.undo()", "undoManager?.redo()",
                       ".keyboardShortcut(\"z\", modifiers: [.command])",
                       ".keyboardShortcut(\"z\", modifiers: [.command, .shift])"] {
            #expect(bar.components(separatedBy: needle).count == 2, "\(needle) should appear once")
        }
    }

    @Test("Every icon named in the source exists, so no button or callout shows an empty gap")
    func icons_AllExist() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0 ..< 3 { root.deleteLastPathComponent() }
        let files = FileManager.default.enumerator(at: root.appendingPathComponent("SaneVideo"), includingPropertiesForKeys: nil)
        let pattern = #/(?:systemName|systemImage|icon): "([a-z0-9.]+)"/#
        var checked = 0
        while let file = files?.nextObject() as? URL {
            guard file.pathExtension == "swift" else { continue }
            for match in try String(contentsOf: file, encoding: .utf8).matches(of: pattern) {
                checked += 1
                let name = String(match.output.1)
                #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "\(file.lastPathComponent): \(name)")
            }
        }
        #expect(checked > 100)
    }

    @Test("Every export choice shows at the smallest window without scrolling")
    @MainActor
    func exportChoices_FitSmallestWindow() {
        let view = ExportConfigurationView(
            exportSettings: .constant(SaneExportSettings()), selectedPreset: .constant(.youtube1080),
            estimateFileSize: { "34.9 MB" }
        )
        // A 600 point window leaves 519 for the sheet; its title, buttons and margins take 185.
        #expect(NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: 520, height: 900)).height <= 334)
    }

    @Test("Trim handles fit the room the clip leaves at each end")
    @MainActor
    func trimHandle_FitsItsSlot() {
        let clip = VideoClip(url: URL(fileURLWithPath: "/dev/null"), duration: CMTime(seconds: 5, preferredTimescale: 600))
        let handle = ClipTrimHandle(
            isLeft: true, clipHeight: 80, pixelsPerSecond: 30, clip: clip, playheadTime: .zero, snapThreshold: 5,
            isDragging: .constant(false), trimOffset: .constant(0)
        )
        #expect(NSHostingController(rootView: handle).sizeThatFits(in: CGSize(width: 200, height: 80)).width == ClipTrimHandle.width)
    }

    @Test("Sliders without tick marks still land on whole steps")
    @MainActor
    func roundedBinding_SnapsToStep() {
        final class Box: @unchecked Sendable { var value = -45.0 }
        let box = Box()
        let binding = Binding(get: { box.value }, set: { box.value = $0 }).rounded(to: 1)
        binding.wrappedValue = -38.4
        #expect(box.value == -38)
        binding.wrappedValue = -20.6
        #expect(box.value == -21)
    }

    @Test("Toolbar project name is shown in full unless it is very long")
    func toolbarProjectName_OnlyShortensVeryLongNames() {
        #expect(EditorToolbarText.projectName(nil) == "Untitled Project")
        #expect(EditorToolbarText.projectName("Quarterly Numbers") == "Quarterly Numbers")
        let long = EditorToolbarText.projectName(String(repeating: "a", count: 80))
        #expect(long.count == EditorToolbarText.maxProjectNameLength)
        #expect(long.hasSuffix("…"))
    }

    @Test("Reopen without visible windows requests main window")
    func mainWindowReopenPolicy_ShowsMainWindowWhenNoVisibleWindows() {
        #expect(MainWindowReopenPolicy.shouldShowMainWindow(hasVisibleWindows: false))
        #expect(!MainWindowReopenPolicy.shouldShowMainWindow(hasVisibleWindows: true))
    }

    @Test("Close click does not count as a reopen request")
    func mainWindowReopenPolicy_IgnoresImmediateCloseReopen() {
        let closedAt = Date()
        #expect(
            !MainWindowReopenPolicy.shouldShowMainWindow(
                hasVisibleWindows: false,
                lastUserCloseAt: closedAt,
                now: closedAt,
                isRecording: false,
                isExporting: false
            )
        )
        #expect(
            MainWindowReopenPolicy.shouldShowMainWindow(
                hasVisibleWindows: false,
                lastUserCloseAt: closedAt,
                now: closedAt,
                isRecording: true,
                isExporting: false
            )
        )
        #expect(
            MainWindowReopenPolicy.shouldShowMainWindow(
                hasVisibleWindows: false,
                lastUserCloseAt: closedAt.addingTimeInterval(-2),
                now: closedAt,
                isRecording: false,
                isExporting: false
            )
        )
    }

    @Test("Stale welcome sheet restore keys are purged")
    func welcomeSheetResidue_PurgesRestoredSheetKeys() {
        let defaults = UserDefaults(suiteName: "sanevideo.welcome-sheet-residue.tests")!
        defaults.removePersistentDomain(forName: "sanevideo.welcome-sheet-residue.tests")
        defaults.set(true, forKey: "NSWindow.SheetPresentationModifier-WelcomeGateView")
        defaults.set("keep", forKey: "unrelated")
        #expect(WelcomeSheetResidue.purge(defaults: defaults) == 1)
        #expect(defaults.object(forKey: "NSWindow.SheetPresentationModifier-WelcomeGateView") == nil)
        #expect(defaults.string(forKey: "unrelated") == "keep")
        defaults.removePersistentDomain(forName: "sanevideo.welcome-sheet-residue.tests")
    }

    @Test("Recording launch schedules preview restore only for live recording mode")
    func launchRecordingPreviewPolicy_SchedulesOnlyForLiveRecording() {
        #expect(LaunchRecordingPreviewPolicy.shouldScheduleRestore(appMode: .recording, isTesting: false))
        #expect(!LaunchRecordingPreviewPolicy.shouldScheduleRestore(appMode: .editing, isTesting: false))
        #expect(!LaunchRecordingPreviewPolicy.shouldScheduleRestore(appMode: .recording, isTesting: true))
    }

    @Test("An open sheet does not block Quit")
    @MainActor
    func openSheet_AllowsQuit() async throws {
        SheetQuitPolicy.install()
        func makeWindow() -> NSWindow {
            let window = NSWindow(
                contentRect: NSRect(x: -4000, y: -4000, width: 300, height: 200),
                styleMask: .titled, backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            return window
        }
        let window = makeWindow()
        let sheet = makeWindow()
        #expect(sheet.preventsApplicationTerminationWhenModal, "macOS blocks Quit unless the sheet opts out")
        window.orderBack(nil)
        defer { window.close() }
        window.beginSheet(sheet, completionHandler: nil)
        #expect(try await eventually { !sheet.preventsApplicationTerminationWhenModal })
        window.endSheet(sheet)
    }

    @Test("Rename Project opens with the project's name every time, not only the first")
    @MainActor
    func renameProject_KeepsNameWhenOpenedAgain() async throws {
        let state = AppState()
        state.projectState.currentProject = VideoProject(name: "Team Meeting")
        let window = NSWindow(
            contentRect: NSRect(x: -4000, y: -4000, width: 400, height: 300),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Color.clear.withGlobalSheets().environment(state))
        window.orderBack(nil)
        defer { window.close() }
        func field(in view: NSView?) -> NSTextField? {
            guard let view else { return nil }
            if let field = view as? NSTextField, field.isEditable { return field }
            return view.subviews.lazy.compactMap { field(in: $0) }.first
        }
        try await Task.sleep(for: .milliseconds(800))
        for attempt in 1 ... 3 {
            NotificationCenter.default.post(name: NSNotification.Name("ShowRenameProjectDialog"), object: nil)
            #expect(try await eventually(timeout: .seconds(2)) { window.attachedSheet != nil },
                    "Rename did not open, attempt \(attempt)")
            let alert = try #require(window.attachedSheet, "Rename did not open, attempt \(attempt)")
            #expect(try await eventually(timeout: .seconds(2)) {
                field(in: alert.contentView)?.stringValue == "Team Meeting"
            }, "attempt \(attempt)")
            window.endSheet(alert, returnCode: .alertSecondButtonReturn)
            #expect(try await eventually(timeout: .seconds(2)) { window.attachedSheet == nil })
        }
    }

    /// The app unlocks every tool as its first window opens. SaneUI reads that as a purchase and, unless told
    /// not to, closes the welcome half a second later. The `true` case shows the fault this guards against.
    @Test("The welcome stays open when the app unlocks itself at launch", arguments: [true, false])
    @MainActor
    func welcome_StaysOpenWhenToolsUnlock(closesOnUnlock: Bool) async throws {
        final class Flag { var closed = false }
        let flag = Flag()
        let suite = "sanevideo.welcome-unlock.tests"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "SANEAPPS_OPEN_SOURCE")
        let license = LicenseService(
            appName: "SaneVideo",
            purchaseBackend: .direct(checkoutURL: LicenseService.directCheckoutURL(appSlug: "sanevideo")),
            proTrial: .init(storageKeyPrefix: suite),
            userDefaults: defaults
        )
        #expect(!license.isPro)
        let host = NSHostingView(rootView: WelcomeGateView(
            appName: "SaneVideo", appIcon: "play.tv", freeFeatures: [], proFeatures: [],
            licenseService: license, autoDismissOnPro: closesOnUnlock, onComplete: { flag.closed = true }
        ).onAppear { license.checkCachedLicense() })
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 720, height: 600), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -4000, y: -4000))
        window.orderBack(nil)
        defer { window.close() }
        for _ in 0 ..< 30 where !flag.closed { try await Task.sleep(for: .milliseconds(100)) }
        #expect(license.isPro)
        #expect(flag.closed == closesOnUnlock)
    }

    /// These screens hide from screen capture or appear only mid-recording, so no photo tour can reach them.
    /// Each is drawn here and saved to the temporary folder for a person to look at.
    @Test("Screens hidden from screen capture still draw their content")
    @MainActor
    func hiddenScreens_DrawTheirContent() async throws {
        let teleprompter = TeleprompterWindow()
        let controls = FloatingControlsWindow()
        let camera = PiPCameraWindow()
        var stages: [NSWindow] = []
        defer { ([teleprompter, controls, camera] + stages).forEach { $0.close() } }
        let finished = QuickAccessOverlay(
            recordingURL: URL(fileURLWithPath: "/dev/null"), thumbnail: nil,
            onEdit: {}, onSave: {}, onShare: {}, onDismiss: {}
        )
        .environment(AppState())
        .frame(width: 900, height: 600)
        let failed = ErrorDisplayView(error: AppError.cameraPermissionDenied, onDismiss: {}).frame(width: 480)

        var screens: [(String, NSView)] = [
            ("teleprompter", try #require(teleprompter.contentView)),
            ("floating-controls", try #require(controls.contentView)),
            ("camera", try #require(camera.contentView))
        ]
        for (name, view) in [("recording-complete", AnyView(finished)), ("error", AnyView(failed))] {
            let host = NSHostingView(rootView: AnyView(view.background(Theme.Colors.editorPanel).environment(\.colorScheme, .dark)))
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            // The recording-complete card stays clear until it appears, and views appear only in a window on screen.
            let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.setFrameOrigin(NSPoint(x: -4000, y: -4000))
            window.orderBack(nil)
            stages.append(window)
            screens.append((name, host))
        }
        // The recording-complete card fades in.
        try await Task.sleep(for: .seconds(1))

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SaneVideoScreens")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, view) in screens {
            view.layoutSubtreeIfNeeded()
            let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds), "\(name) has no size")
            view.cacheDisplay(in: view.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("\(name).png"))
            var shades = Set<Int>()
            for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
                for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
                    guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    shades.insert(Int((color.redComponent + color.greenComponent + color.blueComponent) * color.alphaComponent * 10))
                }
            }
            #expect(shades.count > 5, "\(name) drew blank")
        }
    }
}
