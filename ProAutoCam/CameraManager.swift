import AVFoundation
import Photos
import SwiftUI
import UIKit

// MARK: - Optical Zoom Presets (iPhone 14 Pro Triple Camera)

enum OpticalZoomPreset: String, CaseIterable, Identifiable, Equatable {
    case ultraWide = "0.5x"
    case wide = "1x"
    case opticalCrop2x = "2x"
    case telephoto3x = "3x"

    var id: String { rawValue }

    var displayMultiplier: CGFloat {
        switch self {
        case .ultraWide: return 0.5
        case .wide: return 1.0
        case .opticalCrop2x: return 2.0
        case .telephoto3x: return 3.0
        }
    }
}

// MARK: - Camera Permission & Error State

enum CameraStatus: Equatable {
    case idle
    case running
    case cameraPermissionDenied
    case unavailable(String)
}

// MARK: - Camera Manager (AVFoundation + Auto Scene Configuration)

final class CameraManager: NSObject, ObservableObject, @unchecked Sendable {

    // MARK: Published UI State (MainActor)

    @MainActor @Published private(set) var status: CameraStatus = .idle
    @MainActor @Published private(set) var isFrontCamera: Bool = false
    @MainActor @Published private(set) var activeZoomPreset: OpticalZoomPreset = .wide
    @MainActor @Published private(set) var availableZoomPresets: [OpticalZoomPreset] = OpticalZoomPreset.allCases
    @MainActor @Published private(set) var isCapturing: Bool = false
    @MainActor @Published private(set) var isProcessingPhoto: Bool = false
    @MainActor @Published private(set) var lastCapturedThumbnail: UIImage? = nil
    @MainActor @Published private(set) var statusBannerMessage: String? = nil
    @MainActor @Published private(set) var isAutoMacroActive: Bool = false

    // MARK: Subsystems

    let session = AVCaptureSession()
    let sceneAnalyzer = SceneAnalyzer()
    private let photoEnhancer = PhotoEnhancer()

    // MARK: Dedicated Serial Queues (Thread Safety)

    private let sessionQueue = DispatchQueue(label: "com.proautocam.sessionQueue", qos: .userInitiated)
    private let videoDataQueue = DispatchQueue(label: "com.proautocam.videoDataQueue", qos: .userInteractive)

    // MARK: AVFoundation Pipeline Objects (Access strictly on sessionQueue)

    private var currentDeviceInput: AVCaptureDeviceInput?
    private let photoOutput = AVCapturePhotoOutput()
    private let videoDataOutput = AVCaptureVideoDataOutput()

    private var zoomFactorMap: [OpticalZoomPreset: CGFloat] = [
        .ultraWide: 1.0,
        .wide: 2.0,
        .opticalCrop2x: 4.0,
        .telephoto3x: 6.0
    ]
    private var wideSwitchOverZoom: CGFloat = 2.0
    private var userSelectedPreset: OpticalZoomPreset = .wide
    private var isMacroAutoOverrideActive: Bool = false
    private var isSessionConfigured: Bool = false

    private var pendingBurstFrames: [Data] = []
    private var expectedBurstCount: Int = 1
    private var captureSceneSnapshot = SceneAnalysisResult()
    private var observers: [NSObjectProtocol] = []

    // MARK: Init / Deinit

    override init() {
        super.init()
        sceneAnalyzer.onSceneUpdate = { [weak self] result in
            self?.applySceneConfiguration(result)
        }
        registerLifecycleObservers()
    }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    // MARK: Production Lifecycle & Interruption Observers

    private func registerLifecycleObservers() {
        let nc = NotificationCenter.default

        observers.append(
            nc.addObserver(
                forName: AVCaptureSession.wasInterruptedNotification,
                object: session,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.showTransientBanner("Camera paused")
                }
            }
        )

        observers.append(
            nc.addObserver(
                forName: AVCaptureSession.interruptionEndedNotification,
                object: session,
                queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                self.sessionQueue.async {
                    if self.isSessionConfigured && !self.session.isRunning {
                        self.session.startRunning()
                    }
                }
            }
        )

        observers.append(
            nc.addObserver(
                forName: AVCaptureSession.runtimeErrorNotification,
                object: session,
                queue: .main
            ) { [weak self] notification in
                guard let self else { return }
                let error = notification.userInfo?[AVCaptureSessionErrorKey] as? AVError
                if error?.code == .mediaServicesWereReset {
                    self.sessionQueue.async {
                        if self.isSessionConfigured && !self.session.isRunning {
                            self.session.startRunning()
                        }
                    }
                }
            }
        )

        observers.append(
            nc.addObserver(
                forName: ProcessInfo.thermalStateDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.sceneAnalyzer.updateThermalState(ProcessInfo.processInfo.thermalState)
            }
        )
    }

    // MARK: Optical Zoom Mapping Helper (Testable)

    static func buildOpticalZoomMap(
        switchOverFactors: [CGFloat],
        minZoom: CGFloat,
        maxZoom: CGFloat,
        isTripleCamera: Bool,
        isDualWideCamera: Bool
    ) -> [OpticalZoomPreset: CGFloat] {
        var map: [OpticalZoomPreset: CGFloat] = [:]

        if isTripleCamera, switchOverFactors.count >= 2 {
            let wideFactor = switchOverFactors[0]
            let teleFactor = switchOverFactors[1]
            map[.ultraWide] = minZoom
            map[.wide] = wideFactor
            map[.opticalCrop2x] = min(wideFactor * 2.0, teleFactor)
            map[.telephoto3x] = min(teleFactor, maxZoom)
        } else if isDualWideCamera, let wideFactor = switchOverFactors.first {
            map[.ultraWide] = minZoom
            map[.wide] = wideFactor
            map[.opticalCrop2x] = min(wideFactor * 2.0, maxZoom)
        } else {
            map[.wide] = 1.0
            if maxZoom >= 2.0 {
                map[.opticalCrop2x] = 2.0
            }
        }
        return map
    }

    // MARK: Lifecycle & Permissions

    func start() {
        sceneAnalyzer.updateThermalState(ProcessInfo.processInfo.thermalState)
        Task { @MainActor in
            let cameraGranted = await requestCameraPermission()
            guard cameraGranted else {
                self.status = .cameraPermissionDenied
                return
            }

            let photoStatus = PHPhotoLibrary.authorizationStatus(for: .addOnly)
            if photoStatus == .notDetermined {
                _ = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            }

            self.sceneAnalyzer.startMotionUpdates()
            self.sessionQueue.async { [weak self] in
                guard let self else { return }
                if !self.isSessionConfigured {
                    self.configureSession(position: .back)
                }
                if !self.session.isRunning {
                    self.session.startRunning()
                }
                Task { @MainActor [weak self] in
                    self?.status = .running
                }
            }
        }
    }

    func stop() {
        sceneAnalyzer.stopMotionUpdates()
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning {
                self.session.stopRunning()
            }
        }
    }

    private func requestCameraPermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .video)
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    // MARK: Session Configuration

    private func configureSession(position: AVCaptureDevice.Position) {
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        session.sessionPreset = .photo

        if let existing = currentDeviceInput {
            session.removeInput(existing)
            currentDeviceInput = nil
        }

        guard let device = bestCameraDevice(for: position) else {
            Task { @MainActor [weak self] in
                self?.status = .unavailable("No compatible camera was found on this device.")
            }
            return
        }

        do {
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else {
                Task { @MainActor [weak self] in
                    self?.status = .unavailable("Unable to attach camera input.")
                }
                return
            }
            session.addInput(input)
            currentDeviceInput = input
        } catch {
            Task { @MainActor [weak self] in
                self?.status = .unavailable("Camera initialization failed: \(error.localizedDescription)")
            }
            return
        }

        if !session.outputs.contains(videoDataOutput) {
            videoDataOutput.alwaysDiscardsLateVideoFrames = true
            videoDataOutput.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            ]
            videoDataOutput.setSampleBufferDelegate(self, queue: videoDataQueue)
            if session.canAddOutput(videoDataOutput) {
                session.addOutput(videoDataOutput)
            }
        }

        if !session.outputs.contains(photoOutput) {
            if session.canAddOutput(photoOutput) {
                session.addOutput(photoOutput)
            }
        }

        configureMaxPhotoDimensions(for: device)
        photoOutput.maxPhotoQualityPrioritization = .quality

        if let videoConn = videoDataOutput.connection(with: .video) {
            if videoConn.isVideoRotationAngleSupported(90) {
                videoConn.videoRotationAngle = 90
            }
            if videoConn.isVideoMirroringSupported {
                videoConn.isVideoMirrored = (position == .front)
            }
        }
        if let photoConn = photoOutput.connection(with: .video) {
            if photoConn.isVideoRotationAngleSupported(90) {
                photoConn.videoRotationAngle = 90
            }
            if photoConn.isVideoMirroringSupported {
                photoConn.isVideoMirrored = (position == .front)
            }
        }

        computeOpticalZoomMapping(for: device, position: position)

        if position == .back {
            userSelectedPreset = .wide
            isMacroAutoOverrideActive = false
            applyZoomFactor(zoomFactorMap[.wide] ?? 1.0, on: device, animated: false)
        }

        configureDefaultAutoHardware(on: device)
        isSessionConfigured = true

        let presets = Array(availablePresetsSorted(for: position))
        let isFront = (position == .front)
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isFrontCamera = isFront
            self.availableZoomPresets = presets
            self.activeZoomPreset = .wide
            self.isAutoMacroActive = false
        }
    }

    private func bestCameraDevice(for position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        if position == .back {
            let discovery = AVCaptureDevice.DiscoverySession(
                deviceTypes: [
                    .builtInTripleCamera,
                    .builtInDualWideCamera,
                    .builtInDualCamera,
                    .builtInWideAngleCamera
                ],
                mediaType: .video,
                position: .back
            )
            return discovery.devices.first
        } else {
            let discovery = AVCaptureDevice.DiscoverySession(
                deviceTypes: [
                    .builtInTrueDepthCamera,
                    .builtInWideAngleCamera
                ],
                mediaType: .video,
                position: .front
            )
            return discovery.devices.first
        }
    }

    private func configureMaxPhotoDimensions(for device: AVCaptureDevice) {
        let supported = device.activeFormat.supportedMaxPhotoDimensions
        if let maxDim = supported.max(by: { ($0.width * $0.height) < ($1.width * $1.height) }) {
            photoOutput.maxPhotoDimensions = maxDim
        }
    }

    private func computeOpticalZoomMapping(for device: AVCaptureDevice, position: AVCaptureDevice.Position) {
        guard position == .back else {
            wideSwitchOverZoom = 1.0
            zoomFactorMap = [.wide: 1.0]
            return
        }

        let switchOvers = device.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat($0.doubleValue) }
        zoomFactorMap = Self.buildOpticalZoomMap(
            switchOverFactors: switchOvers,
            minZoom: device.minAvailableVideoZoomFactor,
            maxZoom: device.maxAvailableVideoZoomFactor,
            isTripleCamera: device.deviceType == .builtInTripleCamera,
            isDualWideCamera: device.deviceType == .builtInDualWideCamera
        )
        wideSwitchOverZoom = zoomFactorMap[.wide] ?? 1.0
    }

    private func availablePresetsSorted(for position: AVCaptureDevice.Position) -> [OpticalZoomPreset] {
        guard position == .back else { return [.wide] }
        return OpticalZoomPreset.allCases.filter { zoomFactorMap[$0] != nil }
    }

    private func configureDefaultAutoHardware(on device: AVCaptureDevice) {
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }

            if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
            if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }
            if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                device.whiteBalanceMode = .continuousAutoWhiteBalance
            }
            if device.isLowLightBoostSupported {
                device.automaticallyEnablesLowLightBoostWhenAvailable = true
            }
            device.isSubjectAreaChangeMonitoringEnabled = true
        } catch {
            // Ignore transient lock failure
        }
    }

    // MARK: User Actions

    func selectZoomPreset(_ preset: OpticalZoomPreset) {
        sessionQueue.async { [weak self] in
            guard let self, let device = self.currentDeviceInput?.device else { return }
            guard let factor = self.zoomFactorMap[preset] else { return }

            self.userSelectedPreset = preset
            self.isMacroAutoOverrideActive = false
            self.applyZoomFactor(factor, on: device, animated: true)

            Task { @MainActor [weak self] in
                self?.activeZoomPreset = preset
                self?.isAutoMacroActive = false
            }
        }
    }

    func flipCamera() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let nextPosition: AVCaptureDevice.Position = (self.currentDeviceInput?.device.position == .front) ? .back : .front
            self.sceneAnalyzer.resetState()
            self.configureSession(position: nextPosition)
        }
    }

    func capturePhoto() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            guard self.session.isRunning, let device = self.currentDeviceInput?.device else { return }

            let snapshot = self.captureSceneSnapshot
            let shouldBurst = (snapshot.mode == .actionFreeze) && (device.position == .back)
            let frameCount = shouldBurst ? 3 : 1

            self.pendingBurstFrames.removeAll(keepingCapacity: true)
            self.expectedBurstCount = frameCount

            Task { @MainActor [weak self] in
                self?.isCapturing = true
            }

            if shouldBurst {
                for i in 0..<frameCount {
                    let delay = DispatchTimeInterval.milliseconds(i * 65)
                    self.sessionQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
                        self?.fireSinglePhotoCapture(for: snapshot)
                    }
                }
            } else {
                self.fireSinglePhotoCapture(for: snapshot)
            }
        }
    }

    private func fireSinglePhotoCapture(for scene: SceneAnalysisResult) {
        let settings: AVCapturePhotoSettings
        if photoOutput.availablePhotoCodecTypes.contains(.hevc) {
            settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
        } else {
            settings = AVCapturePhotoSettings()
        }

        settings.maxPhotoDimensions = photoOutput.maxPhotoDimensions
        settings.photoQualityPrioritization = (scene.mode == .actionFreeze) ? .speed : .quality

        if photoOutput.supportedFlashModes.contains(.off) {
            settings.flashMode = .off
        }

        photoOutput.capturePhoto(with: settings, delegate: self)
    }

    // MARK: Intelligent Auto Hardware Control

    private func applySceneConfiguration(_ scene: SceneAnalysisResult) {
        sessionQueue.async { [weak self] in
            guard let self, let device = self.currentDeviceInput?.device else { return }
            self.captureSceneSnapshot = scene

            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }

                switch scene.mode {
                case .portraitAuto:
                    if let point = scene.primarySubjectPoint {
                        if device.isFocusPointOfInterestSupported {
                            device.focusPointOfInterest = point
                        }
                        if device.isExposurePointOfInterestSupported {
                            device.exposurePointOfInterest = point
                        }
                    }
                    if device.isFocusModeSupported(.continuousAutoFocus) {
                        device.focusMode = .continuousAutoFocus
                    }
                    if device.isExposureModeSupported(.continuousAutoExposure) {
                        device.exposureMode = .continuousAutoExposure
                    }
                    device.setExposureTargetBias(0.0, completionHandler: nil)
                    if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                        device.whiteBalanceMode = .continuousAutoWhiteBalance
                    }
                    self.restoreMacroIfNeeded(on: device)

                case .actionFreeze:
                    if let point = scene.primarySubjectPoint, device.isFocusPointOfInterestSupported {
                        device.focusPointOfInterest = point
                    }
                    if device.isFocusModeSupported(.continuousAutoFocus) {
                        device.focusMode = .continuousAutoFocus
                    }

                    if scene.estimatedLux >= 60.0 && device.isExposureModeSupported(.custom) {
                        let targetShutter = CMTime(value: 1, timescale: 500)
                        let clampedDuration = self.clampDuration(targetShutter, for: device)

                        let currentDuration = max(device.exposureDuration.seconds, 1.0 / 50_000.0)
                        let ratio = Float(currentDuration / clampedDuration.seconds)
                        let desiredISO = device.iso * max(1.0, min(ratio, 4.0))
                        let clampedISO = min(max(desiredISO, device.activeFormat.minISO), min(device.activeFormat.maxISO, 1600))

                        device.setExposureModeCustom(duration: clampedDuration, iso: clampedISO, completionHandler: nil)
                    } else if device.isExposureModeSupported(.continuousAutoExposure) {
                        device.exposureMode = .continuousAutoExposure
                        device.setExposureTargetBias(0.0, completionHandler: nil)
                    }
                    self.restoreMacroIfNeeded(on: device)

                case .nightMode:
                    if scene.isDeviceBraced && device.isExposureModeSupported(.custom) {
                        let targetLongShutter = CMTime(value: 1, timescale: 2)
                        let clampedDuration = self.clampDuration(targetLongShutter, for: device)
                        let targetISO = min(max(device.activeFormat.minISO * 4.0, 400.0), min(device.activeFormat.maxISO, 1250.0))
                        device.setExposureModeCustom(duration: clampedDuration, iso: targetISO, completionHandler: nil)
                    } else if device.isExposureModeSupported(.continuousAutoExposure) {
                        device.exposureMode = .continuousAutoExposure
                        device.setExposureTargetBias(0.25, completionHandler: nil)
                    }
                    if device.isFocusModeSupported(.continuousAutoFocus) {
                        device.focusMode = .continuousAutoFocus
                    }
                    self.restoreMacroIfNeeded(on: device)

                case .macro:
                    if device.position == .back,
                       let ultraWideFactor = self.zoomFactorMap[.ultraWide],
                       !self.isMacroAutoOverrideActive,
                       self.userSelectedPreset == .wide {
                        self.isMacroAutoOverrideActive = true
                        self.applyZoomFactorLocked(ultraWideFactor, on: device, animated: true)
                        Task { @MainActor [weak self] in
                            self?.activeZoomPreset = .ultraWide
                            self?.isAutoMacroActive = true
                        }
                    }
                    if device.isExposureModeSupported(.continuousAutoExposure) {
                        device.exposureMode = .continuousAutoExposure
                        device.setExposureTargetBias(0.0, completionHandler: nil)
                    }
                    if device.isFocusModeSupported(.continuousAutoFocus) {
                        device.focusMode = .continuousAutoFocus
                    }

                case .hazeClear:
                    if device.isExposureModeSupported(.continuousAutoExposure) {
                        device.exposureMode = .continuousAutoExposure
                        device.setExposureTargetBias(-0.4, completionHandler: nil)
                    }
                    if device.isFocusModeSupported(.continuousAutoFocus) {
                        device.focusMode = .continuousAutoFocus
                    }
                    self.restoreMacroIfNeeded(on: device)

                case .smartAuto:
                    if device.isExposureModeSupported(.continuousAutoExposure) {
                        device.exposureMode = .continuousAutoExposure
                        device.setExposureTargetBias(0.0, completionHandler: nil)
                    }
                    if device.isFocusModeSupported(.continuousAutoFocus) {
                        device.focusMode = .continuousAutoFocus
                    }
                    if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                        device.whiteBalanceMode = .continuousAutoWhiteBalance
                    }
                    self.restoreMacroIfNeeded(on: device)
                }
            } catch {
                // Transient device lock errors are safe to skip
            }
        }
    }

    private func restoreMacroIfNeeded(on device: AVCaptureDevice) {
        guard isMacroAutoOverrideActive, device.position == .back else { return }
        isMacroAutoOverrideActive = false
        let targetFactor = zoomFactorMap[userSelectedPreset] ?? wideSwitchOverZoom
        applyZoomFactorLocked(targetFactor, on: device, animated: true)
        let restoredPreset = userSelectedPreset
        Task { @MainActor [weak self] in
            self?.activeZoomPreset = restoredPreset
            self?.isAutoMacroActive = false
        }
    }

    private func applyZoomFactor(_ factor: CGFloat, on device: AVCaptureDevice, animated: Bool) {
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            applyZoomFactorLocked(factor, on: device, animated: animated)
        } catch {
            // Ignore lock failure
        }
    }

    private func applyZoomFactorLocked(_ factor: CGFloat, on device: AVCaptureDevice, animated: Bool) {
        let clamped = max(device.minAvailableVideoZoomFactor, min(factor, device.maxAvailableVideoZoomFactor))
        if animated {
            device.ramp(toVideoZoomFactor: clamped, withRate: 12.0)
        } else {
            device.cancelVideoZoomRamp()
            device.videoZoomFactor = clamped
        }
    }

    private func clampDuration(_ target: CMTime, for device: AVCaptureDevice) -> CMTime {
        let minD = device.activeFormat.minExposureDuration
        let maxD = device.activeFormat.maxExposureDuration
        if CMTimeCompare(target, minD) < 0 { return minD }
        if CMTimeCompare(target, maxD) > 0 { return maxD }
        return target
    }
}

// MARK: - AVCaptureVideoDataOutputSampleBufferDelegate

extension CameraManager: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard let device = currentDeviceInput?.device else { return }
        sceneAnalyzer.analyze(
            sampleBuffer: sampleBuffer,
            isFrontCamera: device.position == .front,
            iso: device.iso,
            exposureDurationSeconds: device.exposureDuration.seconds,
            lensAperture: device.lensAperture,
            lensPosition: device.lensPosition,
            currentZoomFactor: device.videoZoomFactor,
            wideSwitchOverZoom: wideSwitchOverZoom
        )
    }
}

// MARK: - AVCapturePhotoCaptureDelegate

extension CameraManager: AVCapturePhotoCaptureDelegate {
    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        sessionQueue.async { [weak self] in
            guard let self else { return }

            if let error {
                self.finishCaptureWithError(error.localizedDescription)
                return
            }

            if let data = photo.fileDataRepresentation() {
                self.pendingBurstFrames.append(data)
            }

            guard self.pendingBurstFrames.count >= self.expectedBurstCount else {
                return
            }

            let framesToProcess = self.pendingBurstFrames
            let sceneSnapshot = self.captureSceneSnapshot
            self.pendingBurstFrames.removeAll(keepingCapacity: true)
            self.expectedBurstCount = 1

            Task { @MainActor [weak self] in
                self?.isCapturing = false
                self?.isProcessingPhoto = true
            }

            Task.detached(priority: .userInitiated) { [weak self] in
                guard let self else { return }
                do {
                    let thumbnail = try await self.photoEnhancer.processAndSave(
                        capturedFrames: framesToProcess,
                        scene: sceneSnapshot
                    )
                    await MainActor.run {
                        self.lastCapturedThumbnail = thumbnail
                        self.isProcessingPhoto = false
                        self.showTransientBanner(
                            framesToProcess.count > 1 ? "Sharpest frame saved" : "Saved to Photos"
                        )
                    }
                } catch {
                    await MainActor.run {
                        self.isProcessingPhoto = false
                        self.showTransientBanner(error.localizedDescription)
                    }
                }
            }
        }
    }

    private func finishCaptureWithError(_ message: String) {
        pendingBurstFrames.removeAll(keepingCapacity: true)
        expectedBurstCount = 1
        Task { @MainActor [weak self] in
            self?.isCapturing = false
            self?.isProcessingPhoto = false
            self?.showTransientBanner(message)
        }
    }

    @MainActor
    private func showTransientBanner(_ message: String) {
        statusBannerMessage = message
        Task {
            try? await Task.sleep(for: .seconds(2.2))
            if statusBannerMessage == message {
                withAnimation(.easeOut(duration: 0.25)) {
                    statusBannerMessage = nil
                }
            }
        }
    }
}
