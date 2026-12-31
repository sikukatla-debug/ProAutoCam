import AVFoundation
import CoreMotion
import Foundation
import Vision

// MARK: - Detected AI Scene Mode

enum AISceneMode: String, CaseIterable, Equatable, Sendable {
    case smartAuto = "Smart Auto"
    case portraitAuto = "Portrait Auto"
    case actionFreeze = "Action Freeze"
    case nightMode = "Night Mode"
    case macro = "Macro"
    case hazeClear = "Haze Clear"

    var symbolName: String {
        switch self {
        case .smartAuto: return "sparkles"
        case .portraitAuto: return "person.crop.circle"
        case .actionFreeze: return "figure.run"
        case .nightMode: return "moon.stars.fill"
        case .macro: return "camera.macro"
        case .hazeClear: return "sun.haze.fill"
        }
    }
}

// MARK: - Scene Analysis Snapshot

struct SceneAnalysisResult: Equatable, Sendable {
    var mode: AISceneMode = .smartAuto
    /// Normalized point in AVFoundation capture device coordinates (0,0 top-left to 1,1 bottom-right).
    var primarySubjectPoint: CGPoint? = nil
    /// Estimated ambient illuminance in lux derived from camera exposure telemetry.
    var estimatedLux: Double = 300.0
    /// Normalized motion score (0.0 = static, 1.0 = rapid motion).
    var motionScore: Double = 0.0
    /// True when CoreMotion detects the iPhone is braced or on a tripod.
    var isDeviceBraced: Bool = false
    /// True when bright sky or low-contrast haze is detected.
    var isHazyOrHighKeySky: Bool = false
    /// True when focus lens position indicates a close-up macro subject.
    var isNearFocus: Bool = false
    /// True when an animal/pet is detected in frame.
    var hasAnimal: Bool = false
    /// Number of detected faces.
    var faceCount: Int = 0
}

// MARK: - Tunable Thresholds

struct SceneAnalyzerThresholds: Sendable {
    /// Analysis cadence (~4.5 FPS).
    var minAnalysisInterval: TimeInterval = 0.22
    /// Ambient lux below which Night Mode engages.
    var nightModeLuxThreshold: Double = 18.0
    /// Frame-to-frame luma MAD threshold (0...1) to classify fast motion.
    var motionThreshold: Double = 0.065
    /// Lens position below which close focus triggers Macro on rear camera (0.0 = nearest, 1.0 = infinity).
    var macroLensPositionThreshold: Float = 0.16
    /// Upper-frame brightness threshold (0...1) for high-key sky detection.
    var brightSkyLumaThreshold: Double = 0.72
    /// Standard deviation of luma below which a bright scene is treated as hazy/low-contrast.
    var hazeContrastStdDevThreshold: Double = 0.145
    /// Roll angle tolerance in degrees to consider the horizon level.
    var horizonLevelToleranceDegrees: Double = 1.2
    /// Gyroscope rotation magnitude (rad/s) threshold for braced/tripod stability.
    var bracedRotationThreshold: Double = 0.035
    /// User acceleration magnitude (G) threshold for braced/tripod stability.
    var bracedAccelerationThreshold: Double = 0.025
    /// Number of consecutive ticks required before switching the active AI mode (prevents UI flicker).
    var modeDebounceCount: Int = 2
}

// MARK: - Real-Time Scene Analyzer (Vision + CoreMotion)

final class SceneAnalyzer: ObservableObject, @unchecked Sendable {

    // MARK: Published UI State (MainActor)

    @MainActor @Published private(set) var currentResult = SceneAnalysisResult()
    @MainActor @Published private(set) var rollAngleDegrees: Double = 0.0
    @MainActor @Published private(set) var isHorizonLevel: Bool = false
    @MainActor @Published private(set) var isDeviceBraced: Bool = false

    // MARK: Configuration

    var thresholds = SceneAnalyzerThresholds()

    // MARK: Private Queues & Synchronization

    private let analysisQueue = DispatchQueue(label: "com.proautocam.sceneAnalyzer", qos: .userInitiated)
    private let motionQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.proautocam.coreMotion"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInteractive
        return queue
    }()

    private let stateLock = NSLock()
    private var isAnalyzingFrame = false
    private var lastAnalysisTimestamp: CFTimeInterval = 0

    // Frame-difference motion buffer (downsampled 32x24 luma grid)
    private let gridWidth = 32
    private let gridHeight = 24
    private var previousLumaGrid: [Float] = []

    // Mode hysteresis state
    private var candidateMode: AISceneMode = .smartAuto
    private var candidateStreak: Int = 0
    private var stableMode: AISceneMode = .smartAuto

    // CoreMotion state
    private let motionManager = CMMotionManager()
    private var latestBracedState = false
    private var bracedSampleCount = 0
    private let requiredBracedSamples = 18 // ~0.6s at 30 Hz
    private var smoothedRollDegrees: Double = 0.0

    // Reusable Vision requests (allocated once per analyzer)
    private lazy var faceRequest: VNDetectFaceRectanglesRequest = {
        let req = VNDetectFaceRectanglesRequest()
        return req
    }()

    private lazy var animalRequest: VNRecognizeAnimalsRequest = {
        let req = VNRecognizeAnimalsRequest()
        return req
    }()

    private lazy var classifyRequest: VNClassifyImageRequest = {
        let req = VNClassifyImageRequest()
        return req
    }()

    private lazy var horizonRequest: VNDetectHorizonRequest = {
        let req = VNDetectHorizonRequest()
        return req
    }()

    // MARK: Callback

    /// Called on `analysisQueue` whenever a new debounced `SceneAnalysisResult` is computed.
    var onSceneUpdate: ((SceneAnalysisResult) -> Void)?

    // MARK: Lifecycle

    func startMotionUpdates() {
        guard motionManager.isDeviceMotionAvailable, !motionManager.isDeviceMotionActive else { return }
        motionManager.deviceMotionUpdateInterval = 1.0 / 30.0
        motionManager.startDeviceMotionUpdates(to: motionQueue) { [weak self] motion, _ in
            guard let self, let motion else { return }
            self.processDeviceMotion(motion)
        }
    }

    func stopMotionUpdates() {
        if motionManager.isDeviceMotionActive {
            motionManager.stopDeviceMotionUpdates()
        }
    }

    func resetState() {
        analysisQueue.async { [weak self] in
            guard let self else { return }
            self.previousLumaGrid.removeAll(keepingCapacity: true)
            self.candidateMode = .smartAuto
            self.candidateStreak = 0
            self.stableMode = .smartAuto
        }
    }

    // MARK: CoreMotion Processing

    private func processDeviceMotion(_ motion: CMDeviceMotion) {
        let g = motion.gravity
        // Roll angle relative to portrait upright orientation (0° when vertical/level)
        let rawRollRadians = atan2(g.x, -g.y)
        let rawRollDegrees = rawRollRadians * 180.0 / .pi

        // Exponential moving average to eliminate micro-jitter
        let alpha = 0.22
        smoothedRollDegrees = smoothedRollDegrees * (1.0 - alpha) + rawRollDegrees * alpha
        let level = abs(smoothedRollDegrees) <= thresholds.horizonLevelToleranceDegrees

        // Tripod / braced stability check
        let r = motion.rotationRate
        let rotMag = sqrt(r.x * r.x + r.y * r.y + r.z * r.z)
        let a = motion.userAcceleration
        let accMag = sqrt(a.x * a.x + a.y * a.y + a.z * a.z)

        let isStillNow = rotMag < thresholds.bracedRotationThreshold &&
                         accMag < thresholds.bracedAccelerationThreshold

        if isStillNow {
            bracedSampleCount = min(bracedSampleCount + 1, requiredBracedSamples + 5)
        } else {
            bracedSampleCount = max(0, bracedSampleCount - 3)
        }
        let braced = bracedSampleCount >= requiredBracedSamples

        stateLock.lock()
        latestBracedState = braced
        stateLock.unlock()

        let rollCopy = smoothedRollDegrees
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.rollAngleDegrees = rollCopy
            self.isHorizonLevel = level
            if self.isDeviceBraced != braced {
                self.isDeviceBraced = braced
            }
        }
    }

    // MARK: Live Video Frame Analysis (4–5 FPS)

    /// Analyzes a live `CMSampleBuffer` without retaining it past the call boundary.
    func analyze(
        sampleBuffer: CMSampleBuffer,
        isFrontCamera: Bool,
        iso: Float,
        exposureDurationSeconds: Double,
        lensAperture: Float,
        lensPosition: Float,
        currentZoomFactor: CGFloat,
        wideSwitchOverZoom: CGFloat
    ) {
        let now = CACurrentMediaTime()

        stateLock.lock()
        let shouldSkip = isAnalyzingFrame || (now - lastAnalysisTimestamp) < thresholds.minAnalysisInterval
        if !shouldSkip {
            isAnalyzingFrame = true
            lastAnalysisTimestamp = now
        }
        let braced = latestBracedState
        stateLock.unlock()

        guard !shouldSkip else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            releaseAnalysisGate()
            return
        }

        // Physical ambient illuminance (lux) from exposure telemetry:
        // EV100 = log2(N^2 / t) - log2(ISO / 100); Lux ≈ 2.5 * 2^EV100
        let safeDuration = max(exposureDurationSeconds, 1.0 / 100_000.0)
        let safeISO = max(Double(iso), 10.0)
        let apertureSq = Double(lensAperture * lensAperture)
        let ev100 = log2(apertureSq / safeDuration) - log2(safeISO / 100.0)
        let estimatedLux = max(0.05, 2.5 * pow(2.0, ev100))

        // Dispatch heavy Vision + luma grid analysis on our dedicated serial queue.
        // CVPixelBuffer is retained by ARC for the duration of this block; CMSampleBuffer is NOT retained.
        analysisQueue.async { [weak self] in
            guard let self else { return }
            defer { self.releaseAnalysisGate() }

            let lumaStats = self.computeLumaAndMotionStats(from: pixelBuffer)

            // Execute Vision requests
            let orientation: CGImagePropertyOrientation = isFrontCamera ? .leftMirrored : .right
            let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: orientation, options: [:])

            var requests: [VNRequest] = [self.faceRequest, self.classifyRequest]
            if !isFrontCamera {
                requests.append(self.animalRequest)
                requests.append(self.horizonRequest)
            }

            do {
                try handler.perform(requests)
            } catch {
                // Non-fatal: continue with telemetry-based classification
            }

            let faces = self.faceRequest.results ?? []
            let animals = isFrontCamera ? [] : (self.animalRequest.results ?? [])
            let classifications = self.classifyRequest.results ?? []

            // Identify primary subject focus point (convert Vision bottom-left to AVFoundation top-left)
            var subjectPoint: CGPoint? = nil
            if let primaryFace = faces.max(by: { ($0.boundingBox.width * $0.boundingBox.height) < ($1.boundingBox.width * $1.boundingBox.height) }) {
                let box = primaryFace.boundingBox
                subjectPoint = CGPoint(x: box.midX, y: 1.0 - box.midY)
            } else if let primaryAnimal = animals.first {
                let box = primaryAnimal.boundingBox
                subjectPoint = CGPoint(x: box.midX, y: 1.0 - box.midY)
            }

            // Semantic cues from VNClassifyImageRequest
            let topLabels = Set(
                classifications
                    .filter { $0.confidence > 0.28 }
                    .prefix(10)
                    .map { $0.identifier.lowercased() }
            )

            let hasSkyOrHazeLabel = !topLabels.isDisjoint(with: [
                "sky", "blue_sky", "cloud", "fog", "haze", "smog", "mist", "overcast", "horizon", "cityscape", "landscape"
            ])
            let hasNightOrStarLabel = !topLabels.isDisjoint(with: [
                "night", "night_sky", "star", "stars", "moon", "fireworks", "city_lights"
            ])
            let hasMacroSubjectLabel = !topLabels.isDisjoint(with: [
                "flower", "insect", "plant", "leaf", "food", "jewelry", "text", "document"
            ])

            let isHighKeySkyOrHaze = !isFrontCamera && (
                (lumaStats.topLumaMean > self.thresholds.brightSkyLumaThreshold && hasSkyOrHazeLabel) ||
                (lumaStats.overallMean > 0.48 && lumaStats.stdDev < self.thresholds.hazeContrastStdDevThreshold && hasSkyOrHazeLabel)
            )

            // Near-focus macro detection on rear camera (avoid triggering when user intentionally zoomed to 2x/3x)
            let isNearWideOrUltraWide = currentZoomFactor <= (wideSwitchOverZoom * 1.15)
            let isNearFocus = !isFrontCamera &&
                              isNearWideOrUltraWide &&
                              (lensPosition < self.thresholds.macroLensPositionThreshold ||
                               (lensPosition < 0.22 && hasMacroSubjectLabel))

            // Determine instantaneous mode priority
            let rawMode = self.classifyMode(
                isFrontCamera: isFrontCamera,
                faceCount: faces.count,
                hasAnimal: !animals.isEmpty,
                motionScore: lumaStats.motionScore,
                estimatedLux: estimatedLux,
                hasNightLabel: hasNightOrStarLabel,
                isNearFocus: isNearFocus,
                isHighKeySkyOrHaze: isHighKeySkyOrHaze
            )

            // Debounce mode changes to prevent flickering
            let debouncedMode = self.applyModeHysteresis(rawMode)

            let result = SceneAnalysisResult(
                mode: debouncedMode,
                primarySubjectPoint: subjectPoint,
                estimatedLux: estimatedLux,
                motionScore: lumaStats.motionScore,
                isDeviceBraced: braced,
                isHazyOrHighKeySky: isHighKeySkyOrHaze,
                isNearFocus: isNearFocus,
                hasAnimal: !animals.isEmpty,
                faceCount: faces.count
            )

            self.onSceneUpdate?(result)

            Task { @MainActor [weak self] in
                self?.currentResult = result
            }
        }
    }

    // MARK: Mode Classification & Hysteresis

    private func classifyMode(
        isFrontCamera: Bool,
        faceCount: Int,
        hasAnimal: Bool,
        motionScore: Double,
        estimatedLux: Double,
        hasNightLabel: Bool,
        isNearFocus: Bool,
        isHighKeySkyOrHaze: Bool
    ) -> AISceneMode {
        // 1. Night / Low Light / Stars takes priority in very dark scenes
        if estimatedLux < thresholds.nightModeLuxThreshold || (hasNightLabel && estimatedLux < 45.0) {
            return .nightMode
        }

        // 2. Front camera with face -> Portrait Auto
        if isFrontCamera && faceCount > 0 {
            return .portraitAuto
        }

        // 3. Fast Motion (pets, kids, vehicles)
        if hasAnimal || motionScore > thresholds.motionThreshold {
            return .actionFreeze
        }

        // 4. Macro close-up
        if isNearFocus {
            return .macro
        }

        // 5. People / Portraits
        if faceCount > 0 {
            return .portraitAuto
        }

        // 6. Bright sky / air pollution / haze
        if isHighKeySkyOrHaze {
            return .hazeClear
        }

        // 7. Default balanced smart auto
        return .smartAuto
    }

    private func applyModeHysteresis(_ rawMode: AISceneMode) -> AISceneMode {
        if rawMode == stableMode {
            candidateMode = rawMode
            candidateStreak = 0
            return stableMode
        }
        if rawMode == candidateMode {
            candidateStreak += 1
            if candidateStreak >= thresholds.modeDebounceCount {
                stableMode = rawMode
                candidateStreak = 0
            }
        } else {
            candidateMode = rawMode
            candidateStreak = 1
        }
        return stableMode
    }

    // MARK: Fast Zero-Allocation Luma & Frame-Difference Motion

    private struct LumaStats {
        let overallMean: Double
        let topLumaMean: Double
        let stdDev: Double
        let motionScore: Double
    }

    private func computeLumaAndMotionStats(from pixelBuffer: CVPixelBuffer) -> LumaStats {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard CVPixelBufferGetPlaneCount(pixelBuffer) >= 1,
              let baseAddress = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) else {
            return LumaStats(overallMean: 0.5, topLumaMean: 0.5, stdDev: 0.2, motionScore: 0.0)
        }

        let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        let buffer = baseAddress.assumingMemoryBound(to: UInt8.self)

        let totalSamples = gridWidth * gridHeight
        var currentGrid = [Float](repeating: 0, count: totalSamples)

        let stepX = max(1, width / gridWidth)
        let stepY = max(1, height / gridHeight)

        var sum: Double = 0
        var sumSq: Double = 0
        var topSum: Double = 0
        var topCount: Int = 0

        // Note: In portrait orientation, the sensor's right/left edge maps to the top of the screen.
        // We sample across the full frame for overall mean/stdDev and the upper third along X for sky brightness.
        let topCutoffX = Int(Double(gridWidth) * 0.35)

        var idx = 0
        for gy in 0..<gridHeight {
            let py = min(height - 1, gy * stepY)
            let rowPtr = buffer.advanced(by: py * bytesPerRow)
            for gx in 0..<gridWidth {
                let px = min(width - 1, gx * stepX)
                let luma = Double(rowPtr[px]) / 255.0
                currentGrid[idx] = Float(luma)
                idx += 1

                sum += luma
                sumSq += luma * luma
                if gx < topCutoffX {
                    topSum += luma
                    topCount += 1
                }
            }
        }

        let countDouble = Double(totalSamples)
        let mean = sum / countDouble
        let variance = max(0.0, (sumSq / countDouble) - (mean * mean))
        let stdDev = sqrt(variance)
        let topMean = topCount > 0 ? (topSum / Double(topCount)) : mean

        // Frame-difference Mean Absolute Difference (MAD)
        var motionMAD: Double = 0.0
        if previousLumaGrid.count == totalSamples {
            var diffSum: Float = 0
            for i in 0..<totalSamples {
                diffSum += abs(currentGrid[i] - previousLumaGrid[i])
            }
            motionMAD = Double(diffSum) / countDouble
        }
        previousLumaGrid = currentGrid

        return LumaStats(
            overallMean: mean,
            topLumaMean: topMean,
            stdDev: stdDev,
            motionScore: motionMAD
        )
    }

    private func releaseAnalysisGate() {
        stateLock.lock()
        isAnalyzingFrame = false
        stateLock.unlock()
    }
}
