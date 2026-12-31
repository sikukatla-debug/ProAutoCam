import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import Photos
import UIKit

// MARK: - Photo Enhancement & Storage Errors

enum PhotoEnhancerError: LocalizedError {
    case emptyInput
    case invalidImageData
    case encodingFailed
    case photoLibraryPermissionDenied
    case saveFailed(Error)

    var errorDescription: String? {
        switch self {
        case .emptyInput:
            return "No captured photo frames were available to process."
        case .invalidImageData:
            return "Unable to decode the captured photo."
        case .encodingFailed:
            return "Unable to encode the enhanced HEIF photo."
        case .photoLibraryPermissionDenied:
            return "Photos permission is required to save images to your Camera Roll."
        case .saveFailed(let underlying):
            return "Could not save photo: \(underlying.localizedDescription)"
        }
    }
}

// MARK: - Photo Enhancer (Core Image + Burst Sharpness + Photos Library)

final class PhotoEnhancer: @unchecked Sendable {

    /// Single reusable GPU-backed CIContext to prevent memory growth across captures.
    private let ciContext: CIContext
    private let displayP3ColorSpace: CGColorSpace

    init() {
        let p3 = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        self.displayP3ColorSpace = p3
        self.ciContext = CIContext(options: [
            .workingColorSpace: p3,
            .cacheIntermediates: false,
            .priorityRequestLow: false
        ])
    }

    // MARK: Public Pipeline

    func processAndSave(
        capturedFrames: [Data],
        scene: SceneAnalysisResult
    ) async throws -> UIImage {
        guard !capturedFrames.isEmpty else {
            throw PhotoEnhancerError.emptyInput
        }

        let bestData = capturedFrames.count > 1
            ? selectSharpestFrame(from: capturedFrames)
            : capturedFrames[0]

        guard let sourceImage = CIImage(data: bestData, options: [.applyOrientationProperty: true]) else {
            throw PhotoEnhancerError.invalidImageData
        }

        let enhancedImage = applyAutoEnhancements(to: sourceImage, scene: scene)

        let outputData: Data
        let isHEIF: Bool
        if let heifData = ciContext.heifRepresentation(
            of: enhancedImage,
            format: .RGBA8,
            colorSpace: displayP3ColorSpace,
            options: [
                kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.92
            ]
        ) {
            outputData = heifData
            isHEIF = true
        } else if let jpegData = ciContext.jpegRepresentation(
            of: enhancedImage,
            colorSpace: displayP3ColorSpace,
            options: [
                kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.92
            ]
        ) {
            outputData = jpegData
            isHEIF = false
        } else {
            throw PhotoEnhancerError.encodingFailed
        }

        try await saveToPhotoLibrary(data: outputData, isHEIF: isHEIF)
        return makeThumbnail(from: enhancedImage) ?? UIImage(data: outputData) ?? UIImage()
    }

    // MARK: Burst Sharpness Selection (Laplacian Variance)

    func selectSharpestFrame(from frames: [Data]) -> Data {
        guard frames.count > 1 else { return frames[0] }

        var bestIndex = 0
        var bestScore: Double = -1.0

        for (index, data) in frames.enumerated() {
            let score = computeLaplacianSharpnessScore(for: data)
            if score > bestScore {
                bestScore = score
                bestIndex = index
            }
        }

        return frames[bestIndex]
    }

    /// Computes variance of the 3x3 Laplacian response on a downscaled luminance copy.
    /// Higher variance indicates crisper edges and less motion blur.
    func computeLaplacianSharpnessScore(for data: Data) -> Double {
        guard let ciImage = CIImage(data: data) else { return 0.0 }

        let targetWidth: CGFloat = 480.0
        let scale = min(1.0, targetWidth / max(ciImage.extent.width, 1.0))
        let resized = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let mono = resized.applyingFilter("CIPhotoEffectMono")

        let weights: [CGFloat] = [
            0,  1, 0,
            1, -4, 1,
            0,  1, 0
        ]
        let laplacian = mono.applyingFilter("CIConvolution3X3", parameters: [
            kCIInputWeightsKey: CIVector(values: weights, count: 9),
            kCIInputBiasKey: 0.5
        ])

        let width = Int(laplacian.extent.width)
        let height = Int(laplacian.extent.height)
        guard width > 4, height > 4 else { return 0.0 }

        var bitmap = [UInt8](repeating: 0, count: width * height)
        ciContext.render(
            laplacian,
            toBitmap: &bitmap,
            rowBytes: width,
            bounds: laplacian.extent,
            format: .L8,
            colorSpace: nil
        )

        var sum: Double = 0
        var sumSq: Double = 0
        let count = Double(bitmap.count)

        for value in bitmap {
            let v = Double(value)
            sum += v
            sumSq += v * v
        }

        let mean = sum / count
        let variance = (sumSq / count) - (mean * mean)
        return max(0.0, variance)
    }

    // MARK: Core Image Scene-Aware Auto Enhancement (Internal for XCTest)

    func applyAutoEnhancements(to image: CIImage, scene: SceneAnalysisResult) -> CIImage {
        var working = image

        let autoOptions: [CIImageAutoAdjustmentOption: Any] = [
            .enhance: true,
            .redEye: scene.mode == .portraitAuto || scene.faceCount > 0
        ]
        let autoFilters = working.autoAdjustmentFilters(options: autoOptions)
        for filter in autoFilters {
            let name = filter.name
            if scene.mode == .nightMode && name.contains("ToneCurve") {
                continue
            }
            filter.setValue(working, forKey: kCIInputImageKey)
            if let output = filter.outputImage {
                working = output
            }
        }

        switch scene.mode {
        case .portraitAuto:
            working = applyHighlightShadow(to: working, highlightAmount: 0.92, shadowAmount: 0.14)
            working = applySharpen(to: working, sharpness: 0.18)

        case .actionFreeze:
            working = applyNoiseReduction(to: working, noiseLevel: 0.015, sharpness: 0.45)
            working = applyHighlightShadow(to: working, highlightAmount: 0.94, shadowAmount: 0.12)

        case .nightMode:
            let denoiseStrength: Double = scene.isDeviceBraced ? 0.022 : 0.038
            working = applyNoiseReduction(to: working, noiseLevel: denoiseStrength, sharpness: 0.35)
            working = applyHighlightShadow(to: working, highlightAmount: 0.85, shadowAmount: 0.22)

        case .macro:
            working = applyHighlightShadow(to: working, highlightAmount: 0.92, shadowAmount: 0.12)
            working = applySharpen(to: working, sharpness: 0.45)

        case .hazeClear:
            working = applyHighlightShadow(to: working, highlightAmount: 0.78, shadowAmount: 0.16)
            working = applyDehazeCurve(to: working)
            working = applySharpen(to: working, sharpness: 0.32)

        case .smartAuto:
            working = applyHighlightShadow(to: working, highlightAmount: 0.90, shadowAmount: 0.12)
            working = applySharpen(to: working, sharpness: 0.25)
        }

        return working.cropped(to: image.extent)
    }

    private func applyHighlightShadow(
        to image: CIImage,
        highlightAmount: Double,
        shadowAmount: Double
    ) -> CIImage {
        image.applyingFilter("CIHighlightShadowAdjust", parameters: [
            "inputHighlightAmount": highlightAmount,
            "inputShadowAmount": shadowAmount
        ])
    }

    private func applyNoiseReduction(
        to image: CIImage,
        noiseLevel: Double,
        sharpness: Double
    ) -> CIImage {
        image.applyingFilter("CINoiseReduction", parameters: [
            "inputNoiseLevel": noiseLevel,
            "inputSharpness": sharpness
        ])
    }

    private func applyDehazeCurve(to image: CIImage) -> CIImage {
        let curved = image.applyingFilter("CIToneCurve", parameters: [
            "inputPoint0": CIVector(x: 0.0, y: 0.0),
            "inputPoint1": CIVector(x: 0.22, y: 0.18),
            "inputPoint2": CIVector(x: 0.50, y: 0.50),
            "inputPoint3": CIVector(x: 0.78, y: 0.81),
            "inputPoint4": CIVector(x: 1.0, y: 1.0)
        ])

        return curved.applyingFilter("CIColorControls", parameters: [
            kCIInputContrastKey: 1.08,
            kCIInputSaturationKey: 1.06,
            kCIInputBrightnessKey: -0.01
        ])
    }

    private func applySharpen(to image: CIImage, sharpness: Double) -> CIImage {
        image.applyingFilter("CISharpenLuminance", parameters: [
            kCIInputSharpnessKey: sharpness
        ])
    }

    // MARK: Photos Library Storage

    private func saveToPhotoLibrary(data: Data, isHEIF: Bool) async throws {
        var status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if status == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        }

        guard status == .authorized || status == .limited else {
            throw PhotoEnhancerError.photoLibraryPermissionDenied
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHPhotoLibrary.shared().performChanges({
                let creationRequest = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.uniformTypeIdentifier = isHEIF ? "public.heic" : "public.jpeg"
                creationRequest.addResource(with: .photo, data: data, options: options)
            }, completionHandler: { success, error in
                if let error {
                    continuation.resume(throwing: PhotoEnhancerError.saveFailed(error))
                } else if success {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: PhotoEnhancerError.encodingFailed)
                }
            })
        }
    }

    // MARK: Thumbnail Generation

    private func makeThumbnail(from image: CIImage) -> UIImage? {
        let maxSide: CGFloat = 240.0
        let scale = min(1.0, maxSide / max(image.extent.width, image.extent.height, 1.0))
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cgImage = ciContext.createCGImage(scaled, from: scaled.extent) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}
