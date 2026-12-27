import XCTest
@testable import Framer

final class SubjectTrackerTests: XCTestCase {
    private func box(_ x: Double, y: Double = 0.5, side: Double = 0.16,
                     kind: SubjectObservation.Kind = .salient, confidence: Double = 0.9) -> Placement {
        CompositionScorer().measure(CGRect(x: x - side / 2, y: y - side / 2, width: side, height: side),
                                    kind: kind, confidence: confidence)
    }

    func testAssociationUsesSourceOverlapProximityAndSize() throws {
        let first = box(0.4)
        let next = box(0.41, side: 0.17)
        let score = try XCTUnwrap(first.affinity(to: next))
        XCTAssertGreaterThan(score, try XCTUnwrap(first.affinity(to: box(0.41, side: 0.17, kind: .face))))
        XCTAssertNil(first.affinity(to: box(0.4, side: 0.48)))
        XCTAssertNil(first.affinity(to: box(0.85)))
        XCTAssertGreaterThan(score, try XCTUnwrap(first.affinity(to: box(0.5))))
    }

    func testJitterIsAttenuatedAndMeasurementsFollowVisibleBox() throws {
        var tracker = SubjectTracker()
        tracker.update([box(0.3)], time: 0)
        var peak = 0.0
        for i in 1...20 {
            let x = i.isMultiple(of: 2) ? 0.306 : 0.294
            let current = try XCTUnwrap(tracker.update([box(x, side: i.isMultiple(of: 2) ? 0.17 : 0.15)],
                                                        time: Double(i) / 4))
            peak = max(peak, abs(current.center.x - 0.3))
            XCTAssertLessThan(abs(current.box.width - 0.16), 0.005)
            XCTAssertEqual(current.distance, hypot(current.center.x - current.nearestThird.x,
                                                   current.center.y - current.nearestThird.y), accuracy: 1e-8)
        }
        XCTAssertLessThan(peak, 0.003)
        XCTAssertEqual(tracker.switches, 0)
    }

    func testMovementKeepsUp() throws {
        var tracker = SubjectTracker()
        for i in 0..<6 {
            let x = 0.2 + Double(i) * 0.08
            let item = try XCTUnwrap(tracker.update([box(x)], time: Double(i) / 4))
            XCTAssertEqual(x, item.center.x, accuracy: 0.014)
            XCTAssertEqual(tracker.misses, 0)
        }
    }

    func testSelectionResistsRankChurnAndRequiresSameChallenger() {
        var tracker = SubjectTracker()
        let a = box(0.2), b = box(0.5, side: 0.24), c = box(0.8, side: 0.24)
        tracker.update([a], time: 0)
        for i in 1...6 {
            tracker.update([i.isMultiple(of: 2) ? b : c, a], time: Double(i) / 4)
            XCTAssertEqual(tracker.current, a)
        }
        tracker.update([b, a], time: 1.75)
        XCTAssertEqual(tracker.current, a)
        tracker.update([b, a], time: 2)
        XCTAssertEqual(tracker.current, b)
        XCTAssertEqual(tracker.switches, 1)
    }

    func testSwitchThresholdsAreConfigurable() {
        var tracker = SubjectTracker()
        tracker.tuning.switchAdvantage = 2
        tracker.tuning.switchSamples = 2
        let a = box(0.2), similar = box(0.7, side: 0.20), larger = box(0.7, side: 0.24)
        tracker.update([a], time: 0)
        for i in 1...4 { tracker.update([similar, a], time: Double(i) / 4) }
        XCTAssertEqual(tracker.current, a)
        tracker.update([larger, a], time: 1.25)
        tracker.update([larger, a], time: 1.5)
        XCTAssertEqual(tracker.current, larger)
    }

    func testFaceSuppressesDuplicateRegionButKeepsDistinctSubjects() {
        let face = box(0.3, side: 0.1, kind: .face)
        let body = box(0.3, y: 0.59, side: 0.35)
        let other = box(0.75)
        XCTAssertEqual(SubjectTracker.candidates([face, body, other]), [face, other])
    }

    func testManualSelectionReleaseAndOverlap() {
        var tracker = SubjectTracker()
        let a = box(0.25, side: 0.25), b = box(0.7), small = box(0.7, side: 0.08)
        tracker.update([a, b], time: 0)
        XCTAssertFalse(tracker.select(at: .zero, in: [a, b], time: 0.1))
        XCTAssertTrue(tracker.select(at: b.center, in: [a, b, small], time: 0.1))
        XCTAssertEqual(tracker.current, small)
        for i in 1...5 { tracker.update([a, small], time: Double(i) / 4) }
        XCTAssertTrue(tracker.locked)
        XCTAssertEqual(tracker.current, small)
        tracker.release()
        for i in 6...8 { tracker.update([a, small], time: Double(i) / 4) }
        XCTAssertFalse(tracker.locked)
        XCTAssertEqual(tracker.current, a)
    }

    func testReacquisitionAndLossNeverTransferLock() {
        var tracker = SubjectTracker()
        let a = box(0.2), b = box(0.8)
        tracker.select(at: a.center, in: [a], time: 0)
        XCTAssertEqual(tracker.update([], time: 0.25), a)
        XCTAssertEqual(tracker.update([b], time: 0.50), a)
        tracker.update([box(0.21)], time: 0.74)
        XCTAssertTrue(tracker.locked)
        XCTAssertEqual(tracker.misses, 0)
        for i in 1...3 { tracker.update([b], time: 0.74 + Double(i) * 0.2) }
        XCTAssertFalse(tracker.locked)
        XCTAssertEqual(tracker.current, b)
        XCTAssertNil(tracker.update([], time: 3))
    }

    func testStaleMatchesCannotRestoreLock() {
        var tracker = SubjectTracker()
        let a = box(0.2)
        tracker.select(at: a.center, in: [a], time: 0)
        tracker.update([a], time: 1)
        XCTAssertFalse(tracker.locked)
        tracker.select(at: a.center, in: [a], time: 1)
        tracker.lose()
        XCTAssertFalse(tracker.locked)
        XCTAssertNil(tracker.current)
    }

    func testSceneCutVersusSmallExposureChange() {
        let first = SceneSignature(samples: [15, 85, 200, 150])
        XCTAssertTrue(SceneSignature(samples: [200, 150, 15, 85]).differs(from: first))
        XCTAssertFalse(SceneSignature(samples: [35, 105, 220, 170]).differs(from: first))
    }

    func testAssociationPerformance() {
        let samples = (0..<12).map { i in
            [box(0.2 + Double(i % 3) * 0.005, kind: .face), box(0.2, side: 0.28),
             box(0.5, side: 0.21), box(0.8)]
        }
        measure {
            var tracker = SubjectTracker()
            for i in 0..<1000 { tracker.update(samples[i % samples.count], time: Double(i) / 4) }
            XCTAssertNotNil(tracker.current)
        }
    }
}
