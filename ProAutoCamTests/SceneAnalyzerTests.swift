import XCTest
@testable import ProAutoCam

final class SceneAnalyzerTests: XCTestCase {

    // MARK: - Physical Ambient Lux Calculation

    func testEstimatedLuxInBrightDaylight() {
        // Sunny 16 rule approximation: f/1.78, 1/2000s, ISO 50 -> bright daylight (thousands of lux)
        let lux = SceneAnalyzer.computeEstimatedLux(
            iso: 50,
            exposureDurationSeconds: 1.0 / 2000.0,
            lensAperture: 1.78
        )
        XCTAssertGreaterThan(lux, 1000.0, "Bright daylight telemetry should estimate > 1000 lux")
    }

    func testEstimatedLuxInDarkNightScene() {
        // Dark room / night street: f/1.78, 1/15s, ISO 1600 -> low lux (< 18)
        let lux = SceneAnalyzer.computeEstimatedLux(
            iso: 1600,
            exposureDurationSeconds: 1.0 / 15.0,
            lensAperture: 1.78
        )
        XCTAssertLessThan(lux, 18.0, "Dark night telemetry should estimate < 18 lux")
    }

    // MARK: - Scene Classification Priority

    func testNightModeTakesPriorityInLowLight() {
        let analyzer = SceneAnalyzer()
        let mode = analyzer.classifyMode(
            isFrontCamera: false,
            faceCount: 1,
            hasAnimal: false,
            motionScore: 0.02,
            estimatedLux: 8.0,
            hasNightLabel: true,
            isNearFocus: false,
            isHighKeySkyOrHaze: false
        )
        XCTAssertEqual(mode, .nightMode)
    }

    func testActionFreezeTriggersForAnimals() {
        let analyzer = SceneAnalyzer()
        let mode = analyzer.classifyMode(
            isFrontCamera: false,
            faceCount: 0,
            hasAnimal: true,
            motionScore: 0.01,
            estimatedLux: 450.0,
            hasNightLabel: false,
            isNearFocus: false,
            isHighKeySkyOrHaze: false
        )
        XCTAssertEqual(mode, .actionFreeze)
    }

    func testActionFreezeTriggersForFastMotion() {
        let analyzer = SceneAnalyzer()
        let mode = analyzer.classifyMode(
            isFrontCamera: false,
            faceCount: 1,
            hasAnimal: false,
            motionScore: 0.12,
            estimatedLux: 500.0,
            hasNightLabel: false,
            isNearFocus: false,
            isHighKeySkyOrHaze: false
        )
        XCTAssertEqual(mode, .actionFreeze)
    }

    func testMacroTriggersForNearFocusOnRearCamera() {
        let analyzer = SceneAnalyzer()
        let mode = analyzer.classifyMode(
            isFrontCamera: false,
            faceCount: 0,
            hasAnimal: false,
            motionScore: 0.01,
            estimatedLux: 300.0,
            hasNightLabel: false,
            isNearFocus: true,
            isHighKeySkyOrHaze: false
        )
        XCTAssertEqual(mode, .macro)
    }

    func testPortraitAutoTriggersForFaces() {
        let analyzer = SceneAnalyzer()
        let mode = analyzer.classifyMode(
            isFrontCamera: true,
            faceCount: 1,
            hasAnimal: false,
            motionScore: 0.01,
            estimatedLux: 250.0,
            hasNightLabel: false,
            isNearFocus: false,
            isHighKeySkyOrHaze: false
        )
        XCTAssertEqual(mode, .portraitAuto)
    }

    func testHazeClearTriggersForBrightHazySky() {
        let analyzer = SceneAnalyzer()
        let mode = analyzer.classifyMode(
            isFrontCamera: false,
            faceCount: 0,
            hasAnimal: false,
            motionScore: 0.01,
            estimatedLux: 2000.0,
            hasNightLabel: false,
            isNearFocus: false,
            isHighKeySkyOrHaze: true
        )
        XCTAssertEqual(mode, .hazeClear)
    }

    func testSmartAutoFallback() {
        let analyzer = SceneAnalyzer()
        let mode = analyzer.classifyMode(
            isFrontCamera: false,
            faceCount: 0,
            hasAnimal: false,
            motionScore: 0.01,
            estimatedLux: 320.0,
            hasNightLabel: false,
            isNearFocus: false,
            isHighKeySkyOrHaze: false
        )
        XCTAssertEqual(mode, .smartAuto)
    }

    // MARK: - Mode Hysteresis / Anti-Flicker

    func testModeHysteresisPreventsSingleFrameFlicker() {
        let analyzer = SceneAnalyzer()
        analyzer.thresholds.modeDebounceCount = 2

        // First tick proposes .hazeClear -> should stay .smartAuto until confirmed
        let first = analyzer.applyModeHysteresis(.hazeClear)
        XCTAssertEqual(first, .smartAuto)

        // Second consecutive tick confirms .hazeClear
        let second = analyzer.applyModeHysteresis(.hazeClear)
        XCTAssertEqual(second, .hazeClear)

        // Single stray frame of .macro should not flicker away from .hazeClear
        let stray = analyzer.applyModeHysteresis(.macro)
        XCTAssertEqual(stray, .hazeClear)
    }
}
