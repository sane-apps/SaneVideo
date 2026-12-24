// Tests for CameraState - camera activation, device management, signal detection

import AVFoundation
@testable import SaneVideo
import Testing

/// Publisher updates arrive asynchronously; wait for the state instead of a fixed delay.
@MainActor
private func waitUntil(timeout: Duration = .seconds(3), _ condition: () -> Bool) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while !condition() {
        if clock.now >= deadline {
            return false
        }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return true
}

@Suite("Camera State Tests")
@MainActor
struct CameraStateTests {
    @Test("Stop camera tears down stale inactive session")
    func stopCameraStopsStaleInactiveSession() {
        let mock = CameraServiceProtocolMock(isActive: false, session: AVCaptureSession())
        let cameraState = CameraState(cameraService: mock)

        cameraState.stopCamera()

        #expect(mock.stopCallCount == 1)
    }

    @Test("Start camera times out instead of loading forever")
    func startCameraTimesOutInsteadOfLoadingForever() async {
        let mock = CameraServiceProtocolMock()
        mock.startHandler = {
            try await Task.sleep(nanoseconds: 5_000_000_000)
        }
        let cameraState = CameraState(
            cameraService: mock,
            startTimeoutNanoseconds: 50_000_000,
            usePermissionlessTestFastPath: false,
            cameraAuthorizationStatus: { .authorized }
        )

        let didStart = await withCheckedContinuation { continuation in
            cameraState.startCamera { didStart in
                continuation.resume(returning: didStart)
            }
        }

        #expect(didStart == false)
        #expect(mock.stopCallCount == 1)
        #expect(cameraState.lastError?.localizedDescription.contains("timed out") == true)
        #expect(cameraState.shouldShowLivePreview == false)
    }

    @Test("Started camera times out when no video signal arrives")
    func startedCameraTimesOutWhenNoVideoSignalArrives() async {
        let mock = CameraServiceProtocolMock(session: AVCaptureSession())
        mock.startHandler = {
            await MainActor.run {
                mock.isActive = true
                mock.isActivePublisherSubject.send(true)
            }
        }
        mock.stopHandler = {
            MainActor.assumeIsolated {
                mock.isActive = false
                mock.session = nil
                mock.hasVideoSignal = false
                mock.isActivePublisherSubject.send(false)
                mock.sessionPublisherSubject.send(nil)
            }
        }
        let cameraState = CameraState(
            cameraService: mock,
            signalTimeoutNanoseconds: 50_000_000,
            usePermissionlessTestFastPath: false,
            cameraAuthorizationStatus: { .authorized }
        )

        let didStart = await withCheckedContinuation { continuation in
            cameraState.startCamera { didStart in
                continuation.resume(returning: didStart)
            }
        }

        #expect(didStart == false)
        #expect(mock.stopCallCount == 1)
        #expect(cameraState.lastError?.localizedDescription.contains("no video signal") == true)
        #expect(cameraState.shouldShowLivePreview == false)
    }

    @Test("Started camera succeeds when video signal arrives")
    func startedCameraSucceedsWhenVideoSignalArrives() async {
        let mock = CameraServiceProtocolMock(session: AVCaptureSession())
        mock.startHandler = {
            await MainActor.run {
                mock.isActive = true
                mock.isActivePublisherSubject.send(true)
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 20_000_000)
                mock.hasVideoSignal = true
            }
        }
        let cameraState = CameraState(
            cameraService: mock,
            signalTimeoutNanoseconds: 200_000_000,
            usePermissionlessTestFastPath: false,
            cameraAuthorizationStatus: { .authorized }
        )

        let didStart = await withCheckedContinuation { continuation in
            cameraState.startCamera { didStart in
                continuation.resume(returning: didStart)
            }
        }

        #expect(didStart == true)
        #expect(mock.stopCallCount == 0)
        #expect(cameraState.shouldShowLivePreview == true)
    }

    // MARK: - Camera Switching Tests

    @Test("Camera surface stays reserved while a session still exists")
    func shouldShowCameraSurfaceWhileSessionExists() {
        let mock = CameraServiceProtocolMock(session: AVCaptureSession())
        let cameraState = CameraState(cameraService: mock)

        #expect(cameraState.shouldShowCameraSurface == true)
        #expect(cameraState.shouldMountLivePreview == false)
        #expect(cameraState.shouldShowLivePreview == false)
    }

    @Test("Live preview waits for first video signal even when session is active")
    func shouldNotShowLivePreviewForActiveSessionWithoutSignal() {
        let mock = CameraServiceProtocolMock(
            isActive: true,
            hasVideoSignal: false,
            session: AVCaptureSession()
        )
        let cameraState = CameraState(cameraService: mock)

        #expect(cameraState.shouldShowCameraSurface == true)
        #expect(cameraState.shouldMountLivePreview == true)
        #expect(cameraState.shouldShowLivePreview == false)
    }

    @Test("Session publisher updates camera preview state")
    func sessionPublisherUpdatesCameraPreviewState() async throws {
        let mock = CameraServiceProtocolMock()
        let cameraState = CameraState(
            cameraService: mock,
            previewWarmupNanoseconds: 20_000_000
        )
        let session = AVCaptureSession()

        mock.session = session
        mock.hasVideoSignal = true
        mock.sessionPublisherSubject.send(session)

        let warmedUp = await waitUntil { cameraState.session === session && !cameraState.isPreviewWarmingUp }
        #expect(warmedUp)
        #expect(cameraState.session === session)
        #expect(cameraState.shouldShowCameraSurface == true)
        #expect(cameraState.shouldMountLivePreview == false)
        #expect(cameraState.shouldShowLivePreview == true)
        #expect(cameraState.isPreviewWarmingUp == false)
    }

    @Test("Preview warmup stays active briefly after session appears")
    func previewWarmupStaysActiveAfterSessionAppears() async throws {
        let mock = CameraServiceProtocolMock(isActive: true)
        let cameraState = CameraState(
            cameraService: mock,
            previewWarmupNanoseconds: 500_000_000
        )
        let session = AVCaptureSession()

        mock.session = session
        mock.sessionPublisherSubject.send(session)

        let started = await waitUntil(timeout: .milliseconds(400)) { cameraState.isPreviewWarmingUp }
        #expect(started, "Warmup should begin when the session appears")

        let ended = await waitUntil { !cameraState.isPreviewWarmingUp }
        #expect(ended, "Warmup should end on its own")
    }

    @Test("Preview shows within a second of the first frame, not after the long fallback timer")
    func previewWarmupEndsSoonAfterFirstFrame() async throws {
        let mock = CameraServiceProtocolMock(isActive: true)
        let cameraState = CameraState(
            cameraService: mock,
            previewWarmupNanoseconds: 60_000_000_000
        )
        let session = AVCaptureSession()

        mock.session = session
        mock.sessionPublisherSubject.send(session)
        let started = await waitUntil(timeout: .milliseconds(400)) { cameraState.isPreviewWarmingUp }
        #expect(started)

        mock.hasVideoSignal = true
        let ended = await waitUntil(timeout: .seconds(1)) { !cameraState.isPreviewWarmingUp }
        #expect(ended, "The first frame should end the warm-up in about 0.3 s")
    }

    @Test("Signal and error publishers update camera preview state")
    func signalAndErrorPublishersUpdateCameraPreviewState() async throws {
        let mock = CameraServiceProtocolMock(session: AVCaptureSession())
        let cameraState = CameraState(cameraService: mock)

        mock.hasVideoSignal = true
        mock.lastError = .cameraUnavailable

        let updated = await waitUntil { cameraState.hasVideoSignal && cameraState.lastError != nil }
        #expect(updated)

        #expect(cameraState.hasVideoSignal == true)
        #expect(cameraState.shouldShowLivePreview == true)
        #expect(cameraState.lastError?.localizedDescription == AppError.cameraUnavailable.localizedDescription)
    }

    @Test("Live preview becomes visible when active signal is present")
    func shouldShowLivePreviewWhenActive() {
        let mock = CameraServiceProtocolMock(
            isActive: true,
            hasVideoSignal: true,
            session: AVCaptureSession()
        )
        let cameraState = CameraState(cameraService: mock)

        #expect(cameraState.shouldShowCameraSurface == true)
        #expect(cameraState.shouldMountLivePreview == true)
        #expect(cameraState.shouldShowLivePreview == true)
    }
}

/// Behaves like the real camera: starting and stopping both take time, a second stop during teardown is
/// dropped, and a start already under way finishes even when its task is cancelled.
@MainActor
private final class SlowCamera {
    let mock = CameraServiceProtocolMock()
    private var isTearingDown = false

    init(startDelay: Duration, stopDelay: Duration) {
        mock.startHandler = { [weak self] in
            await Task.detached { try? await Task.sleep(for: startDelay) }.value
            await self?.waitForTeardown()
            await self?.setRunning(true)
        }
        mock.stopHandler = { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isTearingDown else { return }
                self.isTearingDown = true
                Task { @MainActor in
                    try? await Task.sleep(for: stopDelay)
                    self.isTearingDown = false
                    self.setRunning(false)
                }
            }
        }
    }

    private func waitForTeardown() async {
        while isTearingDown { try? await Task.sleep(for: .milliseconds(2)) }
    }

    private func setRunning(_ running: Bool) {
        mock.isActive = running
        mock.session = running ? AVCaptureSession() : nil
        mock.hasVideoSignal = running
        mock.sessionPublisherSubject.send(mock.session)
        mock.isActivePublisherSubject.send(running)
    }
}

@Suite("Camera on and off", .serialized)
@MainActor
struct CameraOnOffTests {
    /// Turned off just before quitting, the camera says it is not running while macOS is still stopping it.
    /// Quit used to see nothing to wait for, and then hung for as long as macOS took.
    @Test("Quit waits for a camera that is still turning off, but not for ever", arguments: [true, false])
    func quitWaitsForCameraTurningOff(camFinishesInTime: Bool) async throws {
        let camera = SlowCamera(startDelay: .zero, stopDelay: camFinishesInTime ? .milliseconds(50) : .seconds(3))
        try await camera.mock.start()
        camera.mock.stop()
        #expect(camera.mock.session?.isRunning == false)
        #expect(await AppDelegate.released(camera.mock, within: .milliseconds(500)) == camFinishesInTime)
    }

    private func makeApp(_ camera: SlowCamera) -> AppState {
        let appState = AppState()
        appState.cameraState = CameraState(
            cameraService: camera.mock,
            usePermissionlessTestFastPath: false,
            cameraAuthorizationStatus: { .authorized }
        )
        return appState
    }

    private func keepingCameraChoice(_ body: () async throws -> Void) async rethrows {
        let saved = UserDefaults.standard.object(forKey: AppState.cameraWantedKey)
        defer { UserDefaults.standard.set(saved, forKey: AppState.cameraWantedKey) }
        try await body()
    }

    @Test("On, off, on, record, stop, then the button turns the camera off")
    func onOffOnRecordThenOff() async throws {
        try await keepingCameraChoice {
            let camera = SlowCamera(startDelay: .milliseconds(20), stopDelay: .milliseconds(60))
            let appState = makeApp(camera)

            appState.toggleCamera()
            #expect(await waitUntil { appState.cameraState.isActive })
            appState.toggleCamera()
            // Pressed again while the camera is still shutting down.
            appState.toggleCamera()
            #expect(appState.cameraEnabled, "The third press means on")
            try await Task.sleep(for: .milliseconds(200))
            #expect(camera.mock.isActive, "The camera should really be on again")
            #expect(appState.isCameraOn)

            try await camera.mock.start() // the recording engine starts the camera itself
            appState.turnCameraOff() // what finishing a recording does
            #expect(await waitUntil { !camera.mock.isActive }, "Finishing a recording releases the camera")

            appState.toggleCamera()
            #expect(await waitUntil { camera.mock.isActive && appState.cameraState.isActive })
            appState.toggleCamera()
            #expect(await waitUntil { !camera.mock.isActive && !appState.cameraState.isActive })
            #expect(!appState.isCameraOn)
        }
    }

    @Test("The button turns off a camera that a recording started by itself")
    func buttonStopsCameraStartedByRecording() async throws {
        try await keepingCameraChoice {
            let camera = SlowCamera(startDelay: .milliseconds(5), stopDelay: .milliseconds(20))
            let appState = makeApp(camera)

            try await camera.mock.start()
            #expect(await waitUntil { appState.cameraState.isActive })
            #expect(!appState.cameraEnabled)
            #expect(appState.isCameraOn)

            appState.toggleCamera()
            #expect(await waitUntil { !camera.mock.isActive && !appState.cameraState.isActive })
            #expect(!appState.isCameraOn)
        }
    }

    @Test("Off during a slow start leaves the camera off")
    func quickOffDuringStart() async throws {
        try await keepingCameraChoice {
            let camera = SlowCamera(startDelay: .milliseconds(80), stopDelay: .milliseconds(10))
            let appState = makeApp(camera)

            appState.toggleCamera()
            try await Task.sleep(for: .milliseconds(20))
            appState.toggleCamera()
            try await Task.sleep(for: .milliseconds(250))

            #expect(camera.mock.startCallCount == 1)
            #expect(!camera.mock.isActive, "The late start must not leave the camera running")
            #expect(!appState.cameraState.isActive)
            #expect(!appState.isCameraOn)
        }
    }

    @Test("Off and on again during a slow start leaves the camera on")
    func offAndOnDuringStart() async throws {
        try await keepingCameraChoice {
            let camera = SlowCamera(startDelay: .milliseconds(60), stopDelay: .milliseconds(10))
            let appState = makeApp(camera)

            appState.toggleCamera()
            try await Task.sleep(for: .milliseconds(20))
            appState.toggleCamera()
            appState.toggleCamera()
            try await Task.sleep(for: .milliseconds(300))

            #expect(camera.mock.isActive)
            #expect(appState.cameraEnabled)
            #expect(appState.isCameraOn)
        }
    }
}
