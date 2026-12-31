import CoreImage
import UIKit
import XCTest
@testable import ProAutoCam

final class PhotoEnhancerTests: XCTestCase {

    private let context = CIContext()

    // MARK: - Laplacian Sharpness Burst Selection

    func testSelectSharpestFramePicksCrispImageOverBlurredImage() throws {
        let enhancer = PhotoEnhancer()

        // Generate a high-contrast sharp checkerboard pattern (high Laplacian edge variance)
        let sharpCI = CIFilter(name: "CICheckerboardGenerator", parameters: [
            "inputWidth": 16.0,
            "inputSharpness": 1.0,
            "inputColor0": CIColor.black,
            "inputColor1": CIColor.white
        ])!.outputImage!.cropped(to: CGRect(x: 0, y: 0, width: 400, height: 400))

        // Generate heavily blurred version of the exact same scene (low Laplacian edge variance)
        let blurredCI = sharpCI
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 10.0])
            .cropped(to: sharpCI.extent)

        let cs = CGColorSpaceCreateDeviceRGB()
        let sharpData = try XCTUnwrap(context.jpegRepresentation(of: sharpCI, colorSpace: cs))
        let blurredData = try XCTUnwrap(context.jpegRepresentation(of: blurredCI, colorSpace: cs))

        let sharpScore = enhancer.computeLaplacianSharpnessScore(for: sharpData)
        let blurredScore = enhancer.computeLaplacianSharpnessScore(for: blurredData)

        XCTAssertGreaterThan(
            sharpScore,
            blurredScore * 2.0,
            "Sharp frame must score significantly higher than motion-blurred frame"
        )

        let selected = enhancer.selectSharpestFrame(from: [blurredData, sharpData, blurredData])
        XCTAssertEqual(selected, sharpData, "Burst selector must choose the sharpest frame")
    }

    // MARK: - Scene-Aware Core Image Pipelines

    func testAllSceneModesProduceValidEnhancedOutputWithPreservedExtent() {
        let enhancer = PhotoEnhancer()
        let extent = CGRect(x: 0, y: 0, width: 320, height: 240)
        let sampleImage = CIImage(color: CIColor(red: 0.45, green: 0.55, blue: 0.65)).cropped(to: extent)

        for mode in AISceneMode.allCases {
            var scene = SceneAnalysisResult()
            scene.mode = mode
            scene.isDeviceBraced = (mode == .nightMode)
            scene.faceCount = (mode == .portraitAuto) ? 1 : 0

            let output = enhancer.applyAutoEnhancements(to: sampleImage, scene: scene)
            XCTAssertEqual(
                output.extent,
                extent,
                "Mode \(mode.rawValue) should preserve exact source image dimensions"
            )
        }
    }

    // MARK: - Error Handling

    func testEmptyInputThrowsExpectedError() async {
        let enhancer = PhotoEnhancer()
        do {
            _ = try await enhancer.processAndSave(capturedFrames: [], scene: SceneAnalysisResult())
            XCTFail("Expected PhotoEnhancerError.emptyInput")
        } catch let error as PhotoEnhancerError {
            if case .emptyInput = error {
                // Expected
            } else {
                XCTFail("Unexpected PhotoEnhancerError: \(error)")
            }
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }
}
