import XCTest
@testable import Framer

final class CompositionTests: XCTestCase {
    private let engine = RecommendationEngine()
    private let scorer = CompositionScorer()
    private let third = 1.0 / 3

    private func subject(_ x: Double, _ y: Double, scorer: CompositionScorer = .init()) -> Placement {
        let box = CGRect(x: x - 0.05, y: y - 0.05, width: 0.1, height: 0.1)
        let region = SubjectObservation(kind: .face, confidence: 0.9, visionBox: box)
        return scorer.measure(box, for: region)
    }

    private func composition(_ primary: Placement? = nil, tilt: Double? = nil) -> Composition {
        Composition(subjects: primary.map { [$0] } ?? [],
                    horizon: tilt.flatMap { Horizon(radians: $0 * .pi / 180, confidence: 0.9) })
    }

    func testFourIntersectionsAndDistance() {
        for x in [third, 2 * third] {
            for y in [third, 2 * third] {
                let item = subject(x, y)
                XCTAssertEqual(item.distance, 0, accuracy: 1e-9)
                XCTAssertEqual(item.alignment, 1)
                XCTAssertEqual(engine.best(for: composition(item))?.kind, .aligned)
            }
        }
        let item = subject(third - 0.084, third - 0.112)
        XCTAssertEqual(item.distance, 0.14, accuracy: 1e-9)
        XCTAssertEqual(item.alignment, 0.5, accuracy: 1e-9)
        XCTAssertEqual(subject(0.06, 0.06).alignment, 0)
    }

    func testCustomRadiiAndMargin() {
        var custom = scorer
        custom.alignedRadius = 0.08
        custom.edgeMargin = 0.10
        XCTAssertEqual(subject(third + 0.07, third, scorer: custom).alignment, 1)
        XCTAssertTrue(subject(0.14, third, scorer: custom).nearBoundary)
        XCTAssertFalse(subject(0.14, third).nearBoundary)
    }

    func testCenterIsAnAlternative() {
        let center = subject(0.51, 0.49)
        XCTAssertTrue(center.centered)
        XCTAssertEqual(engine.best(for: composition(center))?.kind, .centered)
        XCTAssertFalse(subject(0.57, 0.5).centered)
    }

    func testVisiblePrimaryAndLowEvidenceFiltering() throws {
        let subjects = [
            SubjectObservation(kind: .face, confidence: 1, visionBox: CGRect(x: 0, y: 0, width: 0.22, height: 0.2)),
            SubjectObservation(kind: .face, confidence: 0.2, visionBox: CGRect(x: 0.3, y: 0.1, width: 0.3, height: 0.3)),
            SubjectObservation(kind: .salient, confidence: 1, visionBox: CGRect(x: 0.35, y: 0.1, width: 0.3, height: 0.3)),
            SubjectObservation(kind: .face, confidence: 0.9, visionBox: CGRect(x: 0.2, y: 0.6, width: 0.15, height: 0.2))
        ]
        let scene = SceneObservation(imageSize: CGSize(width: 600, height: 300), subjects: subjects,
                                     horizon: nil, latencyMS: 0, failures: [])
        let result = CompositionAnalyzer().analyze(scene, viewport: CGSize(width: 300, height: 300))
        let primary = try XCTUnwrap(result.primary)
        XCTAssertEqual(result.subjects.count, 2)
        XCTAssertEqual(primary.kind, .face)
        XCTAssertEqual(primary.center.x, 0.1, accuracy: 1e-9)
        XCTAssertEqual(primary.center.y, 0.3, accuracy: 1e-9)
        XCTAssertTrue(primary.nearBoundary)
    }

    func testDirectionsAndDeadBand() {
        for (x, y, kind) in [(0.2, third, Recommendation.Kind.right), (0.46, third, .left),
                             (third, 0.46, .up), (third, 0.2, .down)] {
            XCTAssertEqual(engine.best(for: composition(subject(x, y)))?.kind, kind)
        }
        XCTAssertNil(engine.best(for: composition(subject(third + 0.07, third))))
    }

    func testPriorities() {
        let edge = engine.best(for: composition(subject(0.06, third), tilt: 8))
        XCTAssertEqual(edge?.kind, .space)
        let tilt = engine.best(for: composition(subject(0.2, third), tilt: 8))
        XCTAssertEqual(tilt?.kind, .clockwise)
        XCTAssertEqual(engine.best(for: composition(subject(0.2, third), tilt: 0))?.kind, .right)
    }

    func testNoEvidenceAndHorizonThresholds() {
        XCTAssertNil(engine.best(for: composition()))
        XCTAssertNil(Horizon(radians: .nan, confidence: 1))
        XCTAssertNil(Horizon(radians: 0.1, confidence: 0.64))
        XCTAssertNil(Horizon(radians: .pi / 3, confidence: 1))
        XCTAssertNil(engine.best(for: composition(tilt: 2)))
        XCTAssertEqual(engine.best(for: composition(tilt: -3))?.kind, .counterclockwise)
        XCTAssertEqual(engine.best(for: composition(tilt: 0.5))?.kind, .level)
    }

    func testAdvicePersistsThroughOneWobbleAndClearsOnLoss() {
        var filter = GuidanceFilter()
        let left = composition(subject(0.48, third))
        let right = composition(subject(0.52, third))
        XCTAssertNil(filter.update(left, engine: engine).0)
        XCTAssertNil(filter.update(left, engine: engine).0)
        XCTAssertEqual(filter.update(left, engine: engine).0?.kind, .left)
        XCTAssertEqual(filter.update(right, engine: engine).0?.kind, .left)
        XCTAssertEqual(filter.update(right, engine: engine).0?.kind, .left)
        XCTAssertEqual(filter.update(right, engine: engine).0?.kind, .right)
        XCTAssertNil(filter.update(composition(), engine: engine).0)
    }

    func testAlternatingCandidatesCannotKeepOldAdviceAlive() {
        var filter = GuidanceFilter()
        for _ in 0..<3 { _ = filter.update(composition(subject(0.46, third)), engine: engine) }
        XCTAssertEqual(filter.current?.kind, .left)
        for x in [0.52, 0.41, 0.52] {
            _ = filter.update(composition(subject(x, third)), engine: engine)
        }
        XCTAssertNil(filter.current)
    }

    func testHorizonRequiresAgreementAndVanishesOnLoss() {
        var filter = GuidanceFilter()
        for tilt in [5.0, -4, 5, -3] {
            let update = filter.update(composition(tilt: tilt), engine: engine)
            XCTAssertNil(update.0)
            XCTAssertNil(update.1)
        }
        for _ in 0..<5 { _ = filter.update(composition(tilt: 5), engine: engine) }
        XCTAssertEqual(filter.current?.kind, .clockwise)
        let lost = filter.update(composition(), engine: engine)
        XCTAssertNil(lost.0)
        XCTAssertNil(lost.1)
    }
}
