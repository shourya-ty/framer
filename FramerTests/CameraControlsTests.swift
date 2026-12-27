import XCTest
@testable import Framer

final class CameraControlsTests: XCTestCase {
    func testWideOnlyBoundsAndUnavailableLenses() {
        let fixed = ZoomScale(bounds: 1...1)
        XCTAssertEqual(fixed.presets, [1])
        XCTAssertEqual(fixed.clamped(3), 1)
        let wide = ZoomScale(bounds: 1...6)
        XCTAssertEqual(wide.presets, [1])
        XCTAssertEqual(wide.displayed(2.75), 2.75)
        XCTAssertEqual(wide.clamped(23), 6)
        XCTAssertEqual(wide.clamped(.nan), 1)
    }

    func testVirtualCameraUsesActualSwitchFactorsAndNativeCrops() {
        let scale = ZoomScale(bounds: 1...15, switchFactors: [2, 6.4], wideIndex: 1,
                              nativeCrops: [4, 6.4, 20])
        XCTAssertEqual(scale.wide, 2)
        XCTAssertEqual(scale.presets.map(scale.displayed), [0.5, 1, 2, 3.2])
        XCTAssertEqual(scale.clamped(0.2), 1)
        XCTAssertEqual(scale.displayed(2), 1)
    }

    func testDisplayMultiplierOverridesLegacyFallback() {
        let scale = ZoomScale(bounds: 1...12, switchFactors: [2.5, 8], wideIndex: 1,
                              displayMultiplier: 0.5)
        XCTAssertEqual(scale.wide, 2)
        XCTAssertEqual(scale.displayed(8), 4)
        let fallback = ZoomScale(bounds: 1...4, wideIndex: 3, displayMultiplier: 0)
        XCTAssertEqual(fallback.wide, 1)
        XCTAssertEqual(fallback.multiplier, 1)
    }

    func testZoomLensAndViewportChangesInvalidateInFlightObservations() {
        var settings = AnalysisSettings()
        let viewport = CGSize(width: 300, height: 400)
        settings.invalidate(viewport: viewport, enabled: true)
        let old = AnalysisResult(generation: settings.generation, observation: nil, frequency: nil, completed: 1)
        XCTAssertTrue(settings.accepts(old, now: 1.1))
        settings.invalidate(viewport: viewport, enabled: false)
        XCTAssertFalse(settings.accepts(old, now: 1.1))
        settings.invalidate(viewport: viewport, enabled: true)
        XCTAssertFalse(settings.accepts(old, now: 1.1))
        let fresh = AnalysisResult(generation: settings.generation, observation: nil, frequency: nil, completed: 1.2)
        XCTAssertFalse(settings.accepts(fresh, now: 3))
        settings.invalidate(viewport: CGSize(width: 330, height: 440), enabled: true)
        XCTAssertFalse(settings.accepts(fresh, now: 1.3))
        settings.invalidate(viewport: .zero, enabled: true)
        XCTAssertFalse(settings.enabled)
    }
}
