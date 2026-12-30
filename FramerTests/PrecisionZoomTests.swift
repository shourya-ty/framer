import XCTest
@testable import Framer

final class PrecisionZoomTests: XCTestCase {
    private let rear = ZoomScale(bounds: 1...16, switchFactors: [2, 6], wideIndex: 1, nativeCrops: [4])

    func testIntermediateValuesRoundTripWithoutPresetSnapping() {
        for value in [0.5, 1, 1.2, 1.7, 1.999, 2.4, 3.8, 7.96, 8] {
            let factor = rear.hardware(forDisplayed: value)
            XCTAssertEqual(factor, value * 2, accuracy: 1e-10)
            XCTAssertEqual(rear.displayed(factor), value, accuracy: 1e-10)
        }
        XCTAssertEqual(rear.hardware(forDisplayed: .nan), rear.wide)
        XCTAssertEqual(rear.hardware(forDisplayed: -1), 1)
        XCTAssertEqual(rear.hardware(forDisplayed: 500), 16)
    }

    func testSwitchPositionsAreDistinctFromCropAndWideReference() {
        let system = ZoomScale(bounds: 1...28, switchFactors: [2.5, 9], wideIndex: 1,
                               displayMultiplier: 0.5, nativeCrops: [4, 4, 9, 50])
        XCTAssertEqual(system.lensFactors, [1, 2.5, 9])
        XCTAssertEqual(system.presets, [1, 2, 2.5, 4, 9])
        XCTAssertEqual(system.displayed(system.wide), 1)
        XCTAssertEqual(rear.lensFactors.map(rear.displayed), [0.5, 1, 3])
        XCTAssertEqual(rear.presets.map(rear.displayed), [0.5, 1, 2, 3])
    }

    func testFrontCameraRestrictedRangeAndFixedDevice() {
        var front = CameraControls()
        front.front = true
        front.scale = ZoomScale(bounds: 1.25...3.25, displayMultiplier: 0.8, nativeCrops: [2.5])
        let dial = ZoomDial(scale: front.scale)
        XCTAssertEqual(front.scale.presets, [1.25, 2.5])
        XCTAssertEqual(front.scale.lensFactors, [])
        XCTAssertEqual(dial.factor(from: 2, drag: -900), 3.25)
        XCTAssertEqual(dial.factor(from: 2, drag: 900), 1.25)
        XCTAssertEqual(front.scale.hardware(forDisplayed: 1.7), 2.125, accuracy: 1e-9)
        let fixed = ZoomScale(bounds: 1...1)
        XCTAssertFalse(fixed.adjustable)
        XCTAssertEqual(ZoomDial(scale: fixed).factor(from: 1, drag: -100), 1)
    }

    func testLogarithmicTravelAndTickPositionsAreInverses() {
        let dial = ZoomDial(scale: rear)
        for start in [1.0, 1.68, 3.4, 7.5] {
            XCTAssertEqual(dial.factor(from: start, drag: 0), start, accuracy: 1e-9)
            XCTAssertEqual(dial.factor(from: start, drag: -ZoomDial.octave), start * 2, accuracy: 1e-9)
            for target in [1.0, 2.4, 4.8, 7.6, 16] {
                let offset = dial.offset(of: target, from: start)
                XCTAssertEqual(dial.factor(from: start, drag: -offset), target, accuracy: 1e-8)
            }
        }
    }

    func testReversingAtBothEndStopsRespondsImmediately() {
        var gesture = ZoomDial.Scrub(start: 3)
        let dial = ZoomDial(scale: rear)
        _ = gesture.move(to: 9999, dial: dial)
        XCTAssertEqual(gesture.value, 1)
        _ = gesture.move(to: 9998, dial: dial)
        XCTAssertGreaterThan(gesture.value, 1)
        _ = gesture.move(to: -9999, dial: dial)
        XCTAssertEqual(gesture.value, 16)
        _ = gesture.move(to: -9998, dial: dial)
        XCTAssertLessThan(gesture.value, 16)
    }

    func testLensFeedbackRearmsAfterLeavingBoundaryAndIgnoresCrop() {
        let dial = ZoomDial(scale: rear)
        var scrub = ZoomDial.Scrub(start: 1.99)
        XCTAssertTrue(scrub.move(to: -2, dial: dial))
        XCTAssertFalse(scrub.move(to: 0, dial: dial))
        XCTAssertFalse(scrub.move(to: -2, dial: dial))
        XCTAssertFalse(scrub.move(to: -24, dial: dial))
        XCTAssertTrue(scrub.move(to: 0, dial: dial))
        var crop = ZoomDial.Scrub(start: 3.9)
        XCTAssertFalse(crop.move(to: -12, dial: dial))
        XCTAssertGreaterThan(crop.value, 4)
    }

    func testAccessibleStepsUseDisplayedTenthsAndRespectLimits() {
        let dial = ZoomDial(scale: rear)
        XCTAssertEqual(dial.step(from: 2, increasing: true), 2.2, accuracy: 1e-9)
        XCTAssertEqual(dial.step(from: 2.27, increasing: false), 2.2, accuracy: 1e-9)
        XCTAssertEqual(dial.step(from: 2.27, increasing: true), 2.4, accuracy: 1e-9)
        XCTAssertEqual(dial.step(from: 1, increasing: false), 1)
        XCTAssertEqual(dial.step(from: 16, increasing: true), 16)
    }

    func testPresetHitRegionsIncludeBothEdgesAndCurrentValue() {
        for stops in [rear.presets, [1, 2, 3.4, 4, 6], [1]] {
            for (index, factor) in stops.enumerated() {
                XCTAssertEqual(ZoomDial.stop(at: (Double(index) + 0.5) / Double(stops.count), among: stops), factor)
            }
            XCTAssertEqual(ZoomDial.stop(at: 0, among: stops), stops.first)
            XCTAssertEqual(ZoomDial.stop(at: 1, among: stops), stops.last)
        }
        XCTAssertNil(ZoomDial.stop(at: .nan, among: []))
    }

    func testBurstRetainsOneWriteAndOnlyNewestPendingFactor() throws {
        var queue = ZoomRequests()
        queue.submit(6, ramp: true, front: false)
        let first = try XCTUnwrap(queue.take())
        for i in 1...1000 {
            queue.submit(2 + Double(i) / 1000, ramp: false, front: false)
            XCTAssertNil(queue.take())
        }
        XCTAssertFalse(queue.finish(first))
        let next = try XCTUnwrap(queue.take())
        XCTAssertEqual(next.factor, 3)
        XCTAssertTrue(queue.finish(next))
        XCTAssertNil(queue.take())
    }

    func testCameraSwitchDropsPendingAndRejectsOldResults() throws {
        var queue = ZoomRequests()
        queue.submit(12, ramp: false, front: false)
        let rearRequest = try XCTUnwrap(queue.take())
        queue.submit(14, ramp: false, front: false)
        queue.invalidate()
        XCTAssertNil(queue.captureFactor)
        XCTAssertNil(queue.take())
        queue.submit(1.25, ramp: false, front: true)
        let selfie = try XCTUnwrap(queue.take())
        XCTAssertTrue(selfie.front)
        XCTAssertFalse(queue.finish(rearRequest))
        XCTAssertEqual(queue.inFlight, selfie)
        XCTAssertTrue(queue.finish(selfie))
    }

    func testCaptureFlushesScrubButNeverJumpsAheadOfRamp() throws {
        var queue = ZoomRequests()
        queue.submit(6, ramp: true, front: false)
        let ramp = try XCTUnwrap(queue.take())
        XCTAssertNil(queue.captureFactor)
        queue.submit(3.4, ramp: false, front: false)
        XCTAssertEqual(queue.captureFactor, 3.4)
        XCTAssertFalse(queue.finish(ramp))
        let direct = try XCTUnwrap(queue.take())
        XCTAssertEqual(queue.captureFactor, 3.4)
        XCTAssertTrue(queue.finish(direct))
        XCTAssertNil(queue.captureFactor)
    }
}
