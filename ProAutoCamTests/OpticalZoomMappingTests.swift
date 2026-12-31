import XCTest
@testable import ProAutoCam

final class OpticalZoomMappingTests: XCTestCase {

    func testOpticalZoomPresetsOrderAndMultipliers() {
        let presets = OpticalZoomPreset.allCases
        XCTAssertEqual(presets, [.ultraWide, .wide, .opticalCrop2x, .telephoto3x])
        XCTAssertEqual(presets.map(\.rawValue), ["0.5x", "1x", "2x", "3x"])
        XCTAssertEqual(presets.map(\.displayMultiplier), [0.5, 1.0, 2.0, 3.0])
    }

    func testTripleCameraSwitchOverFactorMapping() {
        // iPhone 14 Pro virtualDeviceSwitchOverVideoZoomFactors = [2, 6]
        let map = CameraManager.buildOpticalZoomMap(
            switchOverFactors: [2.0, 6.0],
            minZoom: 1.0,
            maxZoom: 15.0,
            isTripleCamera: true,
            isDualWideCamera: false
        )
        XCTAssertEqual(map[.ultraWide], 1.0)
        XCTAssertEqual(map[.wide], 2.0)
        XCTAssertEqual(map[.opticalCrop2x], 4.0)
        XCTAssertEqual(map[.telephoto3x], 6.0)
        // Ensures no blurry digital zoom (> 6.0) is mapped
        XCTAssertTrue(map.values.allSatisfy { $0 <= 6.0 })
    }

    func testDualWideCameraFallbackMapping() {
        // Standard iPhone 14 / 15 Dual Wide: switchOver = [2]
        let map = CameraManager.buildOpticalZoomMap(
            switchOverFactors: [2.0],
            minZoom: 1.0,
            maxZoom: 10.0,
            isTripleCamera: false,
            isDualWideCamera: true
        )
        XCTAssertEqual(map[.ultraWide], 1.0)
        XCTAssertEqual(map[.wide], 2.0)
        XCTAssertEqual(map[.opticalCrop2x], 4.0)
        XCTAssertNil(map[.telephoto3x])
    }
}
