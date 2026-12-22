@preconcurrency import AVFoundation
import AppKit
@preconcurrency import Combine
import OSLog

@MainActor
@Observable
final class CameraManager: NSObject, CameraServiceProtocol {

  // MARK: - State Properties

  private(set) var isActive = false {
    didSet { _isActiveSubject.send(isActive) }
  }
  var hasVideoSignal = false {
    didSet { _hasVideoSignalSubject.send(hasVideoSignal) }
  }
  var permissionGranted = false
  var lastError: AppError? {
    didSet { _lastErrorSubject.send(lastError) }
  }
  var session: AVCaptureSession? {
    didSet { _sessionSubject.send(session) }
  }
  var currentCameraID: String?

  private var _isSettingUpSession = false
  private var _isStoppingSession = false

  private let framePublisher = CameraFramePublisher()
  private var cancellables = Set<AnyCancellable>()

  // Cached for the nonisolated setupSession; DiscoverySession reads are thread-safe after creation.
  @ObservationIgnored
  nonisolated(unsafe) private var _cachedDiscoverySession: AVCaptureDevice.DiscoverySession?

  /// Thread-safe: only written once, then read-only.
  nonisolated private var cachedDiscoverySession: AVCaptureDevice.DiscoverySession {
    if let cached = _cachedDiscoverySession {
      return cached
    }
    var deviceTypes: [AVCaptureDevice.DeviceType] = [
      .builtInWideAngleCamera, .external, .continuityCamera
    ]
    if #available(macOS 15.0, *) {
      deviceTypes.append(.deskViewCamera)
    }
    let session = AVCaptureDevice.DiscoverySession(
      deviceTypes: deviceTypes,
      mediaType: .video,
      position: .unspecified
    )
    _cachedDiscoverySession = session
    return session
  }

  private struct SupportedFrameRate {
    let duration: CMTime
    let actualFPS: Double
    let maxSupportedFPS: Double
  }

  // MARK: - Available Cameras

  /// Thread-safe.
  var availableCameras: [AVCaptureDevice] {
    if TestEnvironment.suppressPermissionPrompts && !TestEnvironment.allowsHardwareIntegration {
      return []
    }
    return cachedDiscoverySession.devices
  }

  // MARK: - Protocol Implementation

  private let _isActiveSubject = CurrentValueSubject<Bool, Never>(false)
  private let _hasVideoSignalSubject = CurrentValueSubject<Bool, Never>(false)
  private let _lastErrorSubject = CurrentValueSubject<AppError?, Never>(nil)
  private let _sessionSubject = CurrentValueSubject<AVCaptureSession?, Never>(nil)

  var isActivePublisher: AnyPublisher<Bool, Never> { _isActiveSubject.eraseToAnyPublisher() }
  var hasVideoSignalPublisher: AnyPublisher<Bool, Never> {
    _hasVideoSignalSubject.eraseToAnyPublisher()
  }
  var lastErrorPublisher: AnyPublisher<AppError?, Never> {
    _lastErrorSubject.eraseToAnyPublisher()
  }
  var sessionPublisher: AnyPublisher<AVCaptureSession?, Never> {
    _sessionSubject.eraseToAnyPublisher()
  }

  // MARK: - Camera Switching

  nonisolated static let chosenCameraKey = "lastUsedCameraID"

  struct CameraChoice: Equatable {
    let id: String
    let isSuspended: Bool
  }

  /// Every recording ends by closing the session, and the next one opens a camera again. It must be the one the
  /// person picked, not simply the first in the list, which on a laptop is the built-in one even with the lid closed.
  nonisolated static func cameraToOpen(from cameras: [CameraChoice], chosenID: String?) -> String? {
    let chosen = cameras.first { $0.id == chosenID }
    if let chosen, !chosen.isSuspended { return chosen.id }
    return (cameras.first { !$0.isSuspended } ?? chosen ?? cameras.first)?.id
  }

  func switchCamera(to device: AVCaptureDevice) {
    let deviceID = device.uniqueID
    // Saved first, so a camera picked while the camera is off is used when it turns on.
    UserDefaults.standard.set(deviceID, forKey: Self.chosenCameraKey)
    let deviceName = device.localizedName

    Task.detached(priority: .userInitiated) { [weak self] in
      guard let self, let session = await self.session else { return }

      session.beginConfiguration()

      for input in session.inputs {
        if let deviceInput = input as? AVCaptureDeviceInput,
          deviceInput.device.hasMediaType(.video) {
          session.removeInput(deviceInput)
        }
      }

      do {
        let newInput = try AVCaptureDeviceInput(device: device)
        if session.canAddInput(newInput) {
          session.addInput(newInput)
          await MainActor.run {
            self.currentCameraID = deviceID
          }
          AppLogger.camera.info("Switched to camera: \(deviceName)")
        }
      } catch {
        AppLogger.camera.error("Failed to switch camera: \(error)")
        await MainActor.run {
          self.lastError = .cameraSetupFailed(error)
        }
      }

      session.commitConfiguration()
    }
  }

  // MARK: - Frame Publisher

  // Must be nonisolated to allow access from RecordingEngine's processingQueue.
  // PassthroughSubject is thread-safe internally.
  nonisolated var sampleBufferSubject: PassthroughSubject<CMSampleBuffer, Never> {
    framePublisher.sampleBufferSubject
  }

  // MARK: - Initialization

  override init() {
    super.init()
    Task { @MainActor in
      setupBindings()
    }
  }

  @MainActor
  private func setupBindings() {
    ServiceContainer.shared.permissionManager.cameraStatusPublisher
      .receive(on: DispatchQueue.main)
      .map { $0 == .granted }
      .sink { [weak self] granted in
        self?.permissionGranted = granted
      }
      .store(in: &cancellables)

    framePublisher.onSignalReceived = { [weak self] in
      Task { @MainActor [weak self] in
        self?.hasVideoSignal = true
        AppLogger.camera.debug("Signal received")
      }
    }
  }

  // MARK: - Public API

  func start() async throws {
    // Skip in tests to avoid a TCC crash.
    if TestEnvironment.isTesting {
      AppLogger.camera.info("🧪 CameraManager: Skipping start (Test Environment detected)")
      self.isActive = true
      return
    }

    if TestEnvironment.blocksCapture {
      AppLogger.camera.info("Camera blocked for this run")
      throw AppError.noCameraFound
    }

    ServiceContainer.shared.permissionManager.checkCameraPermission()
    let isAuthorized = ServiceContainer.shared.permissionManager.cameraStatus == .granted

    guard isAuthorized else {
      if TestEnvironment.suppressPermissionPrompts {
        AppLogger.camera.info("Permissionless automation active; skipping camera permission prompt")
        self.lastError = .cameraPermissionDenied
        throw AppError.cameraPermissionDenied
      }
      AppLogger.camera.warning("Camera permission not granted, requesting...")
      let granted = await ServiceContainer.shared.permissionManager.requestCameraPermission()
      if granted {
        AppLogger.camera.info("Permission granted, starting session...")
        try await self.start()
      } else {
        AppLogger.camera.error("Camera permission denied.")
        self.lastError = .cameraPermissionDenied
        throw AppError.cameraPermissionDenied
      }
      return
    }

    // A running session keeps delivering frames and won't signal again, so keep its flag.
    if session?.isRunning != true {
      hasVideoSignal = false
    }
    lastError = nil
    try await self.internalStart()
  }

  private func internalStart() async throws {
    try await waitForPendingWork()

    if let existingSession = session {
      // Reconfigure if format preferences changed since the session was created.
      let resolution = ServiceContainer.shared.userPreferences.recordingResolution
      let fps = ServiceContainer.shared.userPreferences.recordingFPS
      AppLogger.camera.info("📷 Existing session found, checking format matches prefs: \(Int(fps))fps @ \(resolution.displayName)")
      await reconfigureFormatIfNeeded(session: existingSession, resolution: resolution, fps: fps)
      try await startSessionInternal(existingSession)
      return
    }

    _isSettingUpSession = true

    // Fetch prefs on MainActor before entering nonisolated context
    let resolution = ServiceContainer.shared.userPreferences.recordingResolution
    let fps = ServiceContainer.shared.userPreferences.recordingFPS

    let newSession = await setupSession(resolution: resolution, fps: fps)
    _isSettingUpSession = false
    // Turned off during setup: the session was never started, so drop it.
    try Task.checkCancellation()

    guard let session = newSession else {
      AppLogger.camera.error("Failed to start: Session is nil after setup attempt")
      self.lastError = .noCameraFound
      throw AppError.noCameraFound
    }

    try await self.startSessionInternal(session)
  }

  /// A start that arrives during a stop or another start waits for it, then runs.
  private func waitForPendingWork(timeout: TimeInterval = 10) async throws {
    let startTime = Date()
    while _isStoppingSession || _isSettingUpSession {
      if Date().timeIntervalSince(startTime) > timeout {
        throw AppError.cameraSetupFailed(NSError(
          domain: "SaneVideo", code: -3,
          userInfo: [NSLocalizedDescriptionKey: "The camera is still busy. Try again in a moment."]))
      }
      try await Task.sleep(nanoseconds: 50_000_000)
    }
  }

  private func waitForSessionRunning(_ session: AVCaptureSession, timeout: TimeInterval = 2.0) async throws {
    if session.isRunning { return }

    // Polls instead of using KVO; KVO continuations are awkward under Swift 6.
    let startTime = Date()
    let pollInterval: UInt64 = 50_000_000 // 50ms

    while !session.isRunning {
      if Date().timeIntervalSince(startTime) > timeout {
        throw AppError.cameraSetupFailed(NSError(
          domain: "SaneVideo", code: -2,
          userInfo: [NSLocalizedDescriptionKey: "Camera session start timed out after \(timeout)s"]))
      }
      try await Task.sleep(nanoseconds: pollInterval)
    }
  }

  private func startSessionInternal(_ session: AVCaptureSession) async throws {
    if self.session !== session {
      self.session = session
    }
    if !self.isActive {
      self.isActive = true
    }

    if !session.isRunning {
      AppLogger.camera.info("Attempting to start capture session...")

      // Give SwiftUI one run-loop pass to mount AVCaptureVideoPreviewLayer before
      // startRunning. Adding the preview layer after start causes AVFoundation to
      // tear down and rebuild the capture graph, which can leave users on a black
      // camera surface after granting permission.
      try? await Task.sleep(nanoseconds: 100_000_000)
      if try await wasTurnedOff(session) { return }

      // Move startRunning to background to avoid blocking MainActor
      await Task.detached(priority: .userInitiated) {
        session.startRunning()
      }.value

      if try await wasTurnedOff(session) { return }

      AppLogger.camera.info("Session .startRunning() returned. isRunning: \(session.isRunning)")
      // macOS camera effects (set per app in Control Center) run inside this process and cost CPU; log them once per start.
      if let device = (session.inputs.first as? AVCaptureDeviceInput)?.device {
        AppLogger.camera.info(
          "Camera effects: portrait \(device.isPortraitEffectActive), studioLight \(device.isStudioLightActive), centerStage \(device.isCenterStageActive), gestures \(AVCaptureDevice.reactionEffectGesturesEnabled)"
        )
      }

      do {
        try await waitForSessionRunning(session, timeout: 2.0)
        AppLogger.camera.info("✅ Camera session IS running (KVO confirmed)")
      } catch {
        if try await wasTurnedOff(session) { return }
        AppLogger.camera.warning("⚠️ Camera session not running after first attempt, retrying...")

        await Task.detached(priority: .userInitiated) {
          session.startRunning()
        }.value
        if try await wasTurnedOff(session) { return }

        do {
          try await waitForSessionRunning(session, timeout: 2.0)
          AppLogger.camera.info("✅ Camera session started on retry (KVO confirmed)")
        } catch {
          AppLogger.camera.error("❌ Camera session FAILED after retry")
          let error = NSError(
            domain: "SaneVideo", code: -1,
            userInfo: [NSLocalizedDescriptionKey: "Camera session failed to start"])
          clearFailedSession(session)
          self.lastError = .cameraSetupFailed(error)
          throw AppError.cameraSetupFailed(error)
        }
      }
    } else {
      AppLogger.camera.info("Session already running")
    }

    AppLogger.camera.info("CameraManager set to active")
  }

  /// stop() can arrive while startRunning is still working and see nothing running yet. Without this check the
  /// session would start anyway, with nothing left pointing at it to turn it off.
  private func wasTurnedOff(_ startingSession: AVCaptureSession) async throws -> Bool {
    guard session !== startingSession || _isStoppingSession else { return false }
    await Task.detached(priority: .userInitiated) {
      startingSession.stopRunning()
    }.value
    AppLogger.camera.info("Camera was turned off while it was starting")
    try Task.checkCancellation()
    return true
  }

  private func clearFailedSession(_ failedSession: AVCaptureSession) {
    failedSession.stopRunning()
    framePublisher.resetSignalStatus()
    hasVideoSignal = false
    isActive = false
    if session === failedSession {
      session = nil
    }
  }
  func stop() {
    guard !_isStoppingSession else {
      AppLogger.camera.warning("Camera stop already in progress. Ignoring duplicate stop request.")
      return
    }

    guard let activeSession = session else {
      isActive = false
      hasVideoSignal = false
      framePublisher.resetSignalStatus()
      return
    }

    // Keep UI aligned with real hardware state until the session is fully torn down.
    _isStoppingSession = true

    Task {
      if activeSession.isRunning {
        await Task.detached(priority: .userInitiated) {
          activeSession.stopRunning()
        }.value
        AppLogger.camera.info("Session stopped")
      }

      await MainActor.run {
        self.framePublisher.resetSignalStatus()
        self.hasVideoSignal = false
        self.isActive = false
        self.session = nil
        self._isStoppingSession = false
      }
      AppLogger.camera.info("Camera session fully cleared")
    }
  }

  func toggle() {
    Task {
      if isActive {
        stop()
      } else {
        try? await start()
      }
    }
  }

  // Recovery entry point for the watchdog.
  func restartSession() {
    AppLogger.camera.warning("Forcing session restart due to watchdog trigger")
    stop()

    // Wait longer to ensure full teardown completes before restart
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
      AppLogger.camera.info("Starting camera after restart delay")
      Task { try? await self?.start() }
    }
  }

  func requestPermissionAgain() {
    Task { @MainActor in
      ServiceContainer.shared.permissionManager.checkCameraPermission()
    }
  }

  // MARK: - Session Management

  private nonisolated static func supportedFrameDuration(
    for requestedFPS: Double,
    format: AVCaptureDevice.Format
  ) -> SupportedFrameRate? {
    let ranges = format.videoSupportedFrameRateRanges
    guard !ranges.isEmpty else { return nil }

    let maxSupportedFPS = ranges.map(\.maxFrameRate).max() ?? 0
    let candidates = ranges.flatMap { range -> [(duration: CMTime, fps: Double)] in
      [
        (range.minFrameDuration, range.maxFrameRate),
        (range.maxFrameDuration, range.minFrameRate)
      ]
    }
    .filter { candidate in
      candidate.duration.isValid && candidate.duration.seconds > 0 && candidate.fps > 0
    }

    guard let best = candidates.min(by: { lhs, rhs in
      abs(lhs.fps - requestedFPS) < abs(rhs.fps - requestedFPS)
    }) else {
      return nil
    }

    return SupportedFrameRate(
      duration: best.duration,
      actualFPS: best.fps,
      maxSupportedFPS: maxSupportedFPS
    )
  }

  nonisolated private func setupSession(
    resolution: SaneExportSettings.ExportResolution,
    fps: Double
  ) async -> AVCaptureSession? {
    AppLogger.camera.info("Setting up capture session...")
    let session = AVCaptureSession()
    session.beginConfiguration()

    // Short delay to work around CMIO racing on Tahoe ("Connection invalid" errors on fast startup).
    try? await Task.sleep(nanoseconds: 200_000_000)  // 0.2s

    let devices = cachedDiscoverySession.devices
    AppLogger.camera.info("Found \(devices.count) camera devices")

    for device in devices {
      let deviceTypeStr: String
      switch device.deviceType {
      case .continuityCamera:
        deviceTypeStr = "Continuity Camera (iPhone)"
      case .builtInWideAngleCamera:
        deviceTypeStr = "Built-in"
      case .external:
        deviceTypeStr = "External"
      default:
        deviceTypeStr = "Unknown"
      }
      AppLogger.camera.info("Discovered camera: \(device.localizedName) [\(deviceTypeStr)]")
    }

    let cameraID = Self.cameraToOpen(
      from: devices.map { CameraChoice(id: $0.uniqueID, isSuspended: $0.isSuspended) },
      chosenID: UserDefaults.standard.string(forKey: Self.chosenCameraKey))
    guard let camera = devices.first(where: { $0.uniqueID == cameraID }) else {
      AppLogger.camera.error("❌ NO CAMERA DEVICES FOUND! Discovery session was empty.")
      Task { @MainActor in
        self.lastError = .noCameraFound
      }
      return nil
    }

    // Add the input before choosing a format.
    AppLogger.camera.info("Selected camera: \(camera.localizedName)")
    do {
      let input = try AVCaptureDeviceInput(device: camera)
      if session.canAddInput(input) {
        session.addInput(input)
        Task { @MainActor [weak self] in
          self?.currentCameraID = camera.uniqueID
        }
      } else {
        AppLogger.camera.error("Failed to add video input to session")
        Task { @MainActor [weak self] in
          self?.lastError = .cameraSetupFailed(
            NSError(
              domain: "SaneVideo", code: -1,
              userInfo: [NSLocalizedDescriptionKey: "Failed to add video input to session"]))
        }
      }
    } catch {
      AppLogger.camera.error("Failed to setup video input: \(error)")
      Task { @MainActor [weak self] in
        self?.lastError = .cameraSetupFailed(error)
      }
    }

    // Workaround for a Portrait Effects crash on macOS 26.
    var bestSafeFormat: AVCaptureDevice.Format?

    let targetResolution = resolution
    let targetFPS = fps

    AppLogger.camera.info(
      "🎯 Looking for format: \(targetResolution.displayName) @ \(Int(targetFPS))fps")

    AppLogger.camera.info("📷 Camera has \(camera.formats.count) total formats")
    for (index, format) in camera.formats.enumerated() {
      let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
      let maxFps = format.videoSupportedFrameRateRanges.map { $0.maxFrameRate }.max() ?? 0
      let isPortrait = format.isPortraitEffectSupported
      AppLogger.camera.debug("  Format \(index): \(dims.width)x\(dims.height) @ max \(Int(maxFps))fps, portrait=\(isPortrait)")
    }

    // Do not filter by isPortraitEffectSupported: every Mac camera format reports it, so filtering removes them all.
    let safeFormats = camera.formats
    AppLogger.camera.info("📷 Using all \(safeFormats.count) camera formats (portrait filter removed)")

    // Sort by closeness to the target resolution, then by FPS.
    let sortedSafeFormats = safeFormats.sorted { (f1, f2) -> Bool in
      let dim1 = CMVideoFormatDescriptionGetDimensions(f1.formatDescription)
      let dim2 = CMVideoFormatDescriptionGetDimensions(f2.formatDescription)
      let res1 = Int(dim1.width) * Int(dim1.height)
      let res2 = Int(dim2.width) * Int(dim2.height)

      let targetRes = Int(targetResolution.size.width) * Int(targetResolution.size.height)

      let delta1 = abs(res1 - targetRes)
      let delta2 = abs(res2 - targetRes)

      if delta1 != delta2 { return delta1 < delta2 }

      let maxFps1 = f1.videoSupportedFrameRateRanges.map { $0.maxFrameRate }.max() ?? 0
      let maxFps2 = f2.videoSupportedFrameRateRanges.map { $0.maxFrameRate }.max() ?? 0

      // At equal resolution distance, prefer formats that reach targetFPS.
      if maxFps1 >= targetFPS && maxFps2 < targetFPS { return true }
      if maxFps2 >= targetFPS && maxFps1 < targetFPS { return false }

      return maxFps1 > maxFps2  // Otherwise higher is better
    }

    bestSafeFormat = sortedSafeFormats.first

    do {
      try camera.lockForConfiguration()
      defer { camera.unlockForConfiguration() }
      if let safeFormat = bestSafeFormat {
        camera.activeFormat = safeFormat

        if let frameRate = Self.supportedFrameDuration(for: targetFPS, format: safeFormat) {
          camera.activeVideoMinFrameDuration = frameRate.duration
          camera.activeVideoMaxFrameDuration = frameRate.duration

          let dims = CMVideoFormatDescriptionGetDimensions(safeFormat.formatDescription)
          AppLogger.camera.info(
            "✅ Selected SAFE format: \(dims.width)x\(dims.height) @ \(frameRate.actualFPS)fps (max supported: \(frameRate.maxSupportedFPS)fps, requested: \(targetFPS)fps)"
          )

          if frameRate.actualFPS < targetFPS {
            AppLogger.camera.warning("⚠️ Camera format only supports \(frameRate.actualFPS)fps, not requested \(targetFPS)fps")
          }
        } else {
          AppLogger.camera.warning("⚠️ Camera format has no supported frame-rate ranges; leaving system default FPS")
        }
      } else {
        AppLogger.camera.warning(
          "⚠️ No specific 'safe' format found. Falling back to standard presets.")
        if session.canSetSessionPreset(.hd1920x1080) {
          session.sessionPreset = .hd1920x1080
        } else {
          session.sessionPreset = .high
        }

        // Always set frame duration; otherwise the camera defaults to a low FPS (often 15).
        let currentFormat = camera.activeFormat
        if let frameRate = Self.supportedFrameDuration(for: targetFPS, format: currentFormat) {
          camera.activeVideoMinFrameDuration = frameRate.duration
          camera.activeVideoMaxFrameDuration = frameRate.duration
          AppLogger.camera.info("📷 Preset fallback: configured frame rate to \(Int(frameRate.actualFPS))fps (max: \(Int(frameRate.maxSupportedFPS))fps)")
        } else {
          AppLogger.camera.warning("⚠️ Preset fallback format has no supported frame-rate ranges; leaving system default FPS")
        }
      }
    } catch {
      AppLogger.camera.error("Failed to lock device for configuration: \(error)")
      Task { @MainActor in
        self.lastError = .cameraSetupFailed(error)
      }
    }

    let videoOutput = AVCaptureVideoDataOutput()
    videoOutput.videoSettings = [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
    ]
    videoOutput.setSampleBufferDelegate(framePublisher, queue: .global(qos: .userInteractive))
    videoOutput.alwaysDiscardsLateVideoFrames = true

    if session.canAddOutput(videoOutput) {
      session.addOutput(videoOutput)
    }

    session.commitConfiguration()

    return session
  }

  // MARK: - Format Reconfiguration

  /// Reconfigure camera format if preferences have changed since session was created.
  private func reconfigureFormatIfNeeded(
    session: AVCaptureSession,
    resolution: SaneExportSettings.ExportResolution,
    fps: Double
  ) async {
    guard let camera = session.inputs.compactMap({ $0 as? AVCaptureDeviceInput }).first?.device else {
      AppLogger.camera.warning("⚠️ No camera device found for format reconfiguration")
      return
    }

    let currentFormat = camera.activeFormat
    let currentDims = CMVideoFormatDescriptionGetDimensions(currentFormat.formatDescription)
    let currentMaxFPS = currentFormat.videoSupportedFrameRateRanges.map { $0.maxFrameRate }.max() ?? 0
    let currentMinDuration = camera.activeVideoMinFrameDuration
    let currentFPS = currentMinDuration.timescale > 0 ? Double(currentMinDuration.timescale) / Double(currentMinDuration.value) : 0

    let targetWidth = Int32(resolution.size.width)
    let targetHeight = Int32(resolution.size.height)

    AppLogger.camera.info("📷 Current format: \(currentDims.width)x\(currentDims.height) @ \(Int(currentFPS))fps (max: \(Int(currentMaxFPS))fps)")
    AppLogger.camera.info("📷 Target format: \(targetWidth)x\(targetHeight) @ \(Int(fps))fps")

    if currentDims.width == targetWidth && currentDims.height == targetHeight && abs(currentFPS - fps) < 1.0 {
      AppLogger.camera.info("✅ Camera format already matches preferences, skipping reconfiguration")
      return
    }

    AppLogger.camera.info("🔧 Reconfiguring camera format to match preferences...")

    // Same selection logic as setupSession.
    let safeFormats = camera.formats

    let sortedFormats = safeFormats.sorted { (f1, f2) -> Bool in
      let dim1 = CMVideoFormatDescriptionGetDimensions(f1.formatDescription)
      let dim2 = CMVideoFormatDescriptionGetDimensions(f2.formatDescription)
      let res1 = Int(dim1.width) * Int(dim1.height)
      let res2 = Int(dim2.width) * Int(dim2.height)
      let targetRes = Int(targetWidth) * Int(targetHeight)

      let delta1 = abs(res1 - targetRes)
      let delta2 = abs(res2 - targetRes)

      if delta1 != delta2 { return delta1 < delta2 }

      let maxFps1 = f1.videoSupportedFrameRateRanges.map { $0.maxFrameRate }.max() ?? 0
      let maxFps2 = f2.videoSupportedFrameRateRanges.map { $0.maxFrameRate }.max() ?? 0

      if maxFps1 >= fps && maxFps2 < fps { return true }
      if maxFps2 >= fps && maxFps1 < fps { return false }

      return maxFps1 > maxFps2
    }

    guard let bestFormat = sortedFormats.first else {
      AppLogger.camera.warning("⚠️ No suitable format found for reconfiguration")
      return
    }

    do {
      try camera.lockForConfiguration()
      defer { camera.unlockForConfiguration() }

      camera.activeFormat = bestFormat

      guard let frameRate = Self.supportedFrameDuration(for: fps, format: bestFormat) else {
        AppLogger.camera.warning("⚠️ Reconfigured format has no supported frame-rate ranges; leaving system default FPS")
        return
      }

      camera.activeVideoMinFrameDuration = frameRate.duration
      camera.activeVideoMaxFrameDuration = frameRate.duration

      let dims = CMVideoFormatDescriptionGetDimensions(bestFormat.formatDescription)
      AppLogger.camera.info("✅ Reconfigured format: \(dims.width)x\(dims.height) @ \(Int(frameRate.actualFPS))fps (max supported: \(Int(frameRate.maxSupportedFPS))fps)")

      if frameRate.actualFPS < fps {
        AppLogger.camera.warning("⚠️ Camera only supports \(Int(frameRate.actualFPS))fps, not requested \(Int(fps))fps")
      }
    } catch {
      AppLogger.camera.error("❌ Failed to reconfigure camera format: \(error)")
    }
  }
}
