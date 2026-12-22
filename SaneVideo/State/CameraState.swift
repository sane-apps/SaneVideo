import AVFoundation
import Combine
import Foundation
import SwiftUI

private final class CameraStartAttempt: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = false

    func completeStart() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !completed else { return false }
        completed = true
        return true
    }

    func completeTimeout() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !completed else { return false }
        completed = true
        return true
    }
}

@MainActor
@Observable
class CameraState {
    // MARK: - Published Properties

    var isActive = false
    var currentCameraID: String?
    var availableCameras: [AVCaptureDevice] = []
    private var currentSession: AVCaptureSession?
    private var currentHasVideoSignal = false
    private var currentLastError: AppError?
    private(set) var isPreviewWarmingUp = false
    /// True from the moment the camera is told to stop until it reports that it has. Teardown takes a moment,
    /// and a press during it must count as "on" again, not as a second "off".
    private(set) var isStopping = false

    // MARK: - Computed Properties

    var session: AVCaptureSession? { currentSession }
    var hasVideoSignal: Bool { currentHasVideoSignal }
    var lastError: AppError? { currentLastError }
    var isOn: Bool { isActive && !isStopping }
    var shouldShowCameraSurface: Bool { isActive || session != nil }
    var shouldMountLivePreview: Bool { session != nil && isActive }
    var shouldShowLivePreview: Bool { session != nil && hasVideoSignal }
    var audioLevelPublisher: AnyPublisher<Float, Never> { audioService.audioLevelSubject.eraseToAnyPublisher() }
    var videoSampleBufferPublisher: AnyPublisher<CMSampleBuffer, Never> {
        cameraService.sampleBufferSubject.eraseToAnyPublisher()
    }

    // MARK: - Internal Properties

    private let cameraService: CameraServiceProtocol
    private let audioService: AudioService
    private let startTimeoutNanoseconds: UInt64
    private let signalTimeoutNanoseconds: UInt64
    private let previewWarmupNanoseconds: UInt64
    private let usePermissionlessTestFastPath: Bool
    private let cameraAuthorizationStatus: @Sendable () -> AVAuthorizationStatus
    private var cancellables = Set<AnyCancellable>()
    private var hasDiscoveredCameras = false
    private var previewWarmupTask: Task<Void, Never>?
    /// The start still wanted. Stopping or starting again replaces it, so an older start can neither
    /// leave the camera running nor report a failure over a newer one.
    private var currentStart: CameraStartAttempt?
    private var startTask: Task<Void, Never>?

    // MARK: - Initialization

    init(
        cameraService: CameraServiceProtocol? = nil,
        audioService: AudioService? = nil,
        startTimeoutNanoseconds: UInt64 = 5_000_000_000,
        signalTimeoutNanoseconds: UInt64 = 6_000_000_000,
        previewWarmupNanoseconds: UInt64 = 10_000_000_000,
        usePermissionlessTestFastPath: Bool = true,
        cameraAuthorizationStatus: @escaping @Sendable () -> AVAuthorizationStatus = {
            AVCaptureDevice.authorizationStatus(for: .video)
        }
    ) {
        self.cameraService = cameraService ?? ServiceContainer.shared.cameraService
        self.audioService = audioService ?? ServiceContainer.shared.audioService
        self.startTimeoutNanoseconds = startTimeoutNanoseconds
        self.signalTimeoutNanoseconds = signalTimeoutNanoseconds
        self.previewWarmupNanoseconds = previewWarmupNanoseconds
        self.usePermissionlessTestFastPath = usePermissionlessTestFastPath
        self.cameraAuthorizationStatus = cameraAuthorizationStatus
        self.isActive = self.cameraService.isActive
        self.currentSession = self.cameraService.session
        self.currentHasVideoSignal = self.cameraService.hasVideoSignal
        self.currentLastError = self.cameraService.lastError
        setupObserver()
        // Camera discovery waits for refreshCameras() so launch does not wake the CMIO daemon.
    }

    /// Refresh the list of available cameras (call when user interacts with camera picker)
    func refreshCameras() {
        if TestEnvironment.suppressPermissionPrompts && !TestEnvironment.allowsHardwareIntegration {
            availableCameras = [] // Mock empty cameras during test to avoid CMIO activation
            hasDiscoveredCameras = true
            return
        }

        let discoverySession = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external],
            mediaType: .video,
            position: .unspecified
        )
        availableCameras = discoverySession.devices
        hasDiscoveredCameras = true
        AppLogger.camera.debug("Refreshed camera list: \(self.availableCameras.count) devices found")
    }

    func ensureCamerasDiscovered() {
        if !hasDiscoveredCameras {
            refreshCameras()
        }
    }

    private func setupObserver() {
        // Receive on the main queue to respect @MainActor isolation; this fixed a crash.
        cameraService.isActivePublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] active in
                self?.isActive = active
                if !active { self?.isStopping = false }
            }
            .store(in: &cancellables)

        cameraService.hasVideoSignalPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] hasSignal in
                self?.currentHasVideoSignal = hasSignal
                if hasSignal { self?.endPreviewWarmupSoon() }
            }
            .store(in: &cancellables)

        cameraService.lastErrorPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] error in
                self?.currentLastError = error
            }
            .store(in: &cancellables)

        // Receive on the main queue to respect @MainActor isolation; this fixed a crash.
        cameraService.sessionPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] session in
                self?.currentSession = session
                // Check the camera really in use in the Devices menu, also when the app picked it.
                if let input = session?.inputs.lazy.compactMap({ $0 as? AVCaptureDeviceInput }).first {
                    self?.currentCameraID = input.device.uniqueID
                }
                self?.currentHasVideoSignal = self?.cameraService.hasVideoSignal ?? false
                self?.handlePreviewWarmup(for: session)
            }
            .store(in: &cancellables)
    }

    // MARK: - Actions

    func toggleCamera() {
        if usePermissionlessTestFastPath && TestEnvironment.suppressPermissionPrompts && !TestEnvironment.allowsHardwareIntegration {
            isActive.toggle()
            return
        }
        cameraService.toggle()
        AppLogger.camera.info("Toggled camera (Active: \(cameraService.isActive))")
    }

    /// `completion` is called once, unless the camera is turned off or started again first.
    func startCamera(completion: @escaping @Sendable (Bool) -> Void = { _ in }) {
        if usePermissionlessTestFastPath && TestEnvironment.suppressPermissionPrompts && !TestEnvironment.allowsHardwareIntegration {
            isActive = true
            completion(true)
            return
        }

        // Discover cameras here in case the user never opened the picker.
        ensureCamerasDiscovered()
        
        abandonCurrentStart()

        if !cameraService.isActive || isStopping {
            let attempt = CameraStartAttempt()
            currentStart = attempt
            let shouldApplyStartTimeout = cameraAuthorizationStatus() == .authorized
            let timeoutNanoseconds = startTimeoutNanoseconds

            let startTask = Task { @MainActor [weak self, attempt] in
                guard let self else { return }
                do {
                    try await cameraService.start()
                    guard currentStart === attempt else {
                        // Turned off (or timed out) while it was starting.
                        if currentStart == nil { cameraService.stop() }
                        return
                    }

                    if attempt.completeStart() {
                        let didStart = cameraService.isActive
                        if didStart {
                            do {
                                try await waitForVideoSignal(timeoutNanoseconds: signalTimeoutNanoseconds)
                            } catch {
                                guard currentStart === attempt else { return }
                                let appError = Self.normalizedCameraStartError(error)
                                currentLastError = appError
                                cameraService.stop()
                                AppLogger.camera.error("Camera video signal timed out")
                                completion(false)
                                return
                            }
                            guard currentStart === attempt else { return }
                            currentLastError = nil
                            AppLogger.camera.info("Started camera")
                        } else if currentLastError == nil {
                            currentLastError = cameraService.lastError ?? .cameraUnavailable
                            AppLogger.camera.error("Camera start returned without an active session")
                        }
                        completion(didStart)
                    }
                } catch {
                    if currentStart === attempt, attempt.completeStart() {
                        let appError = Self.normalizedCameraStartError(error)
                        currentLastError = appError
                        cameraService.stop()
                        AppLogger.camera.error("Failed to start camera: \(appError.localizedDescription)")
                        completion(false)
                    }
                }
            }

            self.startTask = startTask

            if shouldApplyStartTimeout {
                Task { @MainActor [weak self, attempt, timeoutNanoseconds] in
                    try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                    guard let self, currentStart === attempt, attempt.completeTimeout() else { return }

                    abandonCurrentStart()
                    let timeoutError = Self.cameraStartTimeoutError()
                    currentLastError = timeoutError
                    cameraService.stop()
                    AppLogger.camera.error("Camera start timed out")
                    completion(false)
                }
            }
        } else {
            completion(true)
        }
    }

    func stopCamera() {
        abandonCurrentStart()
        if cameraService.isActive || cameraService.session != nil {
            isStopping = cameraService.isActive
            cameraService.stop()
            AppLogger.camera.info("Stopped camera")
        } else {
            isActive = false
        }
        cancelPreviewWarmup()
    }

    private func abandonCurrentStart() {
        currentStart = nil
        startTask?.cancel()
        startTask = nil
    }

    // MARK: - Camera Switching

    func switchCamera(to device: AVCaptureDevice) {
        if let cameraManager = cameraService as? CameraManager {
            cameraManager.switchCamera(to: device)
            currentCameraID = device.uniqueID
        }
    }

    private static func normalizedCameraStartError(_ error: Error) -> AppError {
        if let appError = error as? AppError {
            return appError
        }
        return .cameraSetupFailed(error)
    }

    private static func cameraStartTimeoutError() -> AppError {
        .cameraSetupFailed(NSError(
            domain: "SaneVideo.CameraState",
            code: -1001,
            userInfo: [
                NSLocalizedDescriptionKey: "Camera startup timed out. Check Camera permission and close other apps using the camera."
            ]
        ))
    }

    private func waitForVideoSignal(timeoutNanoseconds: UInt64) async throws {
        guard cameraService.session != nil else { return }
        guard cameraService.isActive else { return }
        guard !cameraService.hasVideoSignal else { return }

        let deadline = ContinuousClock.now + .nanoseconds(Int(timeoutNanoseconds))
        while ContinuousClock.now < deadline {
            try await Task.sleep(nanoseconds: 100_000_000)
            if cameraService.hasVideoSignal || currentHasVideoSignal {
                return
            }
        }

        throw Self.cameraSignalTimeoutError()
    }

    private func handlePreviewWarmup(for session: AVCaptureSession?) {
        guard let session else {
            cancelPreviewWarmup()
            return
        }

        previewWarmupTask?.cancel()
        isPreviewWarmingUp = true
        if currentHasVideoSignal {
            endPreviewWarmupSoon()
            return
        }
        let warmupNanoseconds = previewWarmupNanoseconds

        previewWarmupTask = Task { @MainActor [weak self, weak session] in
            try? await Task.sleep(nanoseconds: warmupNanoseconds)
            guard let self, let session, self.currentSession === session else { return }
            self.isPreviewWarmingUp = false
        }
    }

    /// Frames are arriving: show them after a short beat that skips the dark frames a camera sends while it
    /// adjusts exposure. The long timer stays only as a fallback.
    private func endPreviewWarmupSoon() {
        guard isPreviewWarmingUp, let session = currentSession else { return }
        previewWarmupTask?.cancel()
        previewWarmupTask = Task { @MainActor [weak self, weak session] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard let self, let session, self.currentSession === session else { return }
            self.isPreviewWarmingUp = false
            AppLogger.camera.info("Camera preview visible")
        }
    }

    private func cancelPreviewWarmup() {
        previewWarmupTask?.cancel()
        previewWarmupTask = nil
        isPreviewWarmingUp = false
    }

    private static func cameraSignalTimeoutError() -> AppError {
        .cameraSetupFailed(NSError(
            domain: "SaneVideo.CameraState",
            code: -1002,
            userInfo: [
                NSLocalizedDescriptionKey: "Camera started, but no video signal arrived. Check Camera permission and close other apps using the camera."
            ]
        ))
    }
}
