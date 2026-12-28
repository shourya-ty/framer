import XCTest
@testable import Framer

final class TechniqueTests: XCTestCase {
    private let source = CGSize(width: 960, height: 1280)
    private let search = CandidateSearch()

    private func subject(_ x: Double, _ y: Double, size: Double = 0.18) -> Placement {
        CompositionScorer().measure(
            CGRect(x: x - size / 2, y: y - size / 2, width: size, height: size),
            kind: .salient, confidence: 0.94)
    }

    private func features(_ grid: LumaGrid, _ subjects: [Placement] = []) -> [TechniqueEvidence] {
        let regions = RegionalAnalysis(grid: grid, subjects: subjects, explore: true)
        return search.proposal(.frame, grid: grid, subjects: subjects, source: source, regions: regions).evidence
    }

    func testCenteredCanWorkWithoutSymmetry() {
        let grid = LumaGrid { x, y in
            if (24..<40).contains(x) && (24..<40).contains(y) { return 0.85 }
            return Double((x * 13 + y * 7) % 23) / 60
        }
        let result = features(grid, [subject(0.5, 0.5, size: 0.25)])
        XCTAssertTrue(result.contains { $0.technique == .centered })
        XCTAssertFalse(result.contains { $0.technique == .symmetry || $0.technique == .thirds })
    }

    func testGoldenGeometryAndNearestFit() {
        for x in [0.381966, 0.618034] {
            for y in [0.381966, 0.618034] {
                let item = subject(x, y)
                XCTAssertEqual(item.goldenDistance, 0, accuracy: 0.00001)
                XCTAssertGreaterThan(item.distance, 0.06)
                let grid = LumaGrid { x, y in (x / 8 + y / 8) % 2 == 0 ? 0.2 : 0.8 }
                let result = features(grid, [item])
                XCTAssertTrue(result.contains { $0.technique == .golden })
                XCTAssertFalse(result.contains { $0.technique == .thirds })
            }
        }
    }

    func testMirroredStructureAcrossBothAxesAndLocalAxis() {
        let grid = LumaGrid { x, y in
            let d = min(x, 63 - x)
            return Double((d * d + min(y, 63 - y) * 7) % 23) / 23
        }
        let m = grid.measure(.frame)
        XCTAssertGreaterThan(m.leftRight, 0.98)
        XCTAssertGreaterThan(m.topBottom, 0.98)
        let local = LumaGrid { x, y in
            let d = min(x, 43 - x)
            return Double(abs(d * d + 3 * y) % 19) / 19
        }
        XCTAssertTrue(StructuralAnalysis(local).mirrorWindows().contains { abs($0.midX - 22.0 / 64) < 0.001 })
    }

    func testUniformWallAndGradientCannotClaimSymmetryOrRhythm() {
        for grid in [LumaGrid { _, _ in 0.6 }, LumaGrid { x, _ in Double(x) / 64 }] {
            XCTAssertFalse(
                features(grid).contains { [.pattern, .symmetry, .minimal, .lines, .enclosure].contains($0.technique) })
        }
    }

    func testTwoLongEdgesConvergingAtDetail() {
        let path = LumaGrid { x, y in
            if abs(x - 32) <= 4 && abs(y - 26) <= 4 { return (x / 3 + y / 3) % 2 == 0 ? 0.25 : 0.7 }
            return y > 26 && abs(x - 32) <= (y - 26) / 2 ? 0.85 : 0.12
        }
        let lines = StructuralAnalysis(path).convergence(subjects: [])
        XCTAssertEqual(lines?.regions.count, 3)
        XCTAssertEqual(lines?.regions.first?.minX, 0.5)
        XCTAssertTrue(features(path).contains { $0.technique == .lines })
    }

    func testNoiseParallelEdgesAndEmptyPointDoNotLead() {
        let random = LumaGrid { x, y in Double((x * 71 + y * 19 + x * y * 23) % 109) / 109 }
        let parallel = LumaGrid { x, _ in x % 8 < 4 ? 0.2 : 0.9 }
        let empty = LumaGrid { x, y in y > 26 && abs(x - 32) <= (y - 26) / 2 ? 0.85 : 0.12 }
        for grid in [random, parallel, empty] { XCTAssertNil(StructuralAnalysis(grid).convergence(subjects: [])) }
        XCTAssertFalse(features(random).contains { $0.technique == .pattern })
    }

    func testPatternInterruptionNeedsNeighbors() {
        var profile = Array(repeating: 0.0, count: 32)
        for i in stride(from: 2, through: 30, by: 4) { profile[i] = 12 }
        XCTAssertNil(LumaGrid.rhythm(profile).gap)
        profile[14] = 0
        XCTAssertEqual(LumaGrid.rhythm(profile).gap, 14)
        XCTAssertGreaterThan(LumaGrid.rhythm(profile).score, 0.68)
        XCTAssertEqual(LumaGrid.rhythm([0, 0, 12, 0, 0, 12, 0, 0, 0, 0, 0, 0]).score, 0)
    }

    func testEnclosureRequiresContinuousSidesAndInteriorDetail() {
        func frame(filled: Bool, open: Bool) -> LumaGrid {
            LumaGrid { x, y in
                guard (10..<54).contains(x), y < 54, open || y >= 10 else { return 0.1 }
                if filled && (23..<41).contains(x) && (23..<41).contains(y) { return 0.35 }
                return 0.84
            }
        }
        XCTAssertTrue(features(frame(filled: true, open: false)).contains { $0.technique == .enclosure })
        XCTAssertNil(StructuralAnalysis(frame(filled: false, open: false)).enclosure())
        XCTAssertNil(StructuralAnalysis(frame(filled: true, open: true)).enclosure())
    }

    func testJuxtapositionRequiresDifferenceAndRetainsBothElements() throws {
        let pair = [subject(0.25, 0.5), subject(0.75, 0.5)]
        let grid = LumaGrid { x, _ in x < 32 ? 0.12 : 0.88 }
        let regions = RegionalAnalysis(grid: grid, subjects: pair, explore: true)
        let base = search.proposal(.frame, grid: grid, subjects: pair, source: source, regions: regions)
        let evidence = try XCTUnwrap(base.evidence.first { $0.technique == .contrast })
        XCTAssertEqual(evidence.regions.count, 2)
        let single = search.proposal(
            CGRect(x: 0, y: 0, width: 0.55, height: 1), grid: grid, subjects: pair, source: source)
        XCTAssertTrue(search.losesContext(single, base))
        XCTAssertFalse(features(LumaGrid { _, _ in 0.5 }, pair).contains { $0.technique == .contrast })
    }

    func testQuietBackgroundNeedsAFocalArea() {
        let grid = LumaGrid { x, y in (13..<25).contains(x) && (26..<38).contains(y) ? 0.9 : 0.15 }
        let result = features(grid, [subject(0.30, 0.50)])
        XCTAssertTrue(result.contains { $0.technique == .minimal })
        XCTAssertFalse(features(grid).contains { $0.technique == .minimal })
        XCTAssertFalse(features(LumaGrid { _, _ in 0.1 }, [subject(0.30, 0.50)]).contains { $0.technique == .minimal })
    }

    func testSpatialColorContrastAndNeutralFallback() {
        let palette = LumaGrid(rgb: { x, _ in x < 32 ? SIMD3(0.95, 0.15, 0.05) : SIMD3(0.05, 0.55, 0.9) })
        XCTAssertTrue(features(palette).contains { $0.technique == .color && $0.regions.count == 2 })
        let gray = LumaGrid(rgb: { x, _ in SIMD3(repeating: Double(x) / 64) })
        XCTAssertFalse(features(gray).contains { [.color, .accent].contains($0.technique) })
    }

    func testTonalAccentNeedsSurroundingContrast() {
        let light = LumaGrid { x, y in (24..<40).contains(x) && (16..<32).contains(y) ? 0.95 : 0.13 }
        XCTAssertTrue(features(light).contains { $0.technique == .light })
        XCTAssertFalse(features(LumaGrid { _, y in y < 8 ? 1 : 0.1 }).contains { $0.technique == .light })
    }

    func testStrongRhythmSuppressesCompetingGeometryAndRoll() {
        let grid = LumaGrid { x, _ in (x / 8) % 2 == 0 ? 0.1 : 0.9 }
        let p = subject(0.21, 0.41)
        let v = PhotoAssessment(
            metrics: grid.measure(.frame), subjects: [p], learned: .init(overall: 0.9, utility: false))
        XCTAssertEqual(v.verdict, .strong)
        XCTAssertNil(RecommendationEngine().coaching(v, stableAngle: 7))
        XCTAssertNil(v.action)
    }

    func testCoachNeedsHorizontalEvidenceAndNeverMovesTowardThirdsByDefault() {
        var m = SceneMetrics()
        m.contrast = 0.2
        m.localContrast = 0.07
        let p = subject(0.24, 0.48)
        let engine = RecommendationEngine()
        let value = PhotoAssessment(metrics: m, subjects: [p], learned: nil)
        XCTAssertNil(engine.coaching(value, stableAngle: 6))
        m.horizontalEdges = 0.74
        let horizontal = PhotoAssessment(metrics: m, subjects: [p], learned: nil)
        XCTAssertNotNil(engine.coaching(horizontal, stableAngle: 6))
        XCTAssertNil(engine.coaching(horizontal, stableAngle: 2.8))
    }

    func testDuplicateContentDespiteDifferentLabelsAndLocations() {
        let grid = LumaGrid { x, y in (x / 4 + y / 4) % 2 == 0 ? 0.15 : 0.75 }
        let a = search.proposal(CGRect(x: 0, y: 0, width: 0.5, height: 1), grid: grid, subjects: [], source: source)
        let b = Proposal(
            rect: CGRect(x: 0.5, y: 0, width: 0.5, height: 1), technique: .color, fit: 0.90,
            metrics: a.metrics, subjects: [], merit: a.merit, signature: a.signature)
        XCTAssertTrue(search.similar(a, b))
    }

    func testBoundedAndDeterministicStrategyRanking() {
        let grid = LumaGrid(rgb: { x, y in
            let v = Double((x / 4 + y / 8) % 2) * 0.7 + 0.1
            return x < 32 ? SIMD3(v, 0.05, 0.1) : SIMD3(0.1, v, 0.9)
        })
        let first = search.shortlist(grid: grid, subjects: [], source: source, limit: 99)
        let next = search.shortlist(grid: grid, subjects: [], source: source, limit: 4)
        XCTAssertFalse(first.isEmpty)
        XCTAssertEqual(first.map(\.rect), next.map(\.rect))
        XCTAssertLessThanOrEqual(first.count, 4)
        XCTAssertTrue(search.shortlist(grid: grid, subjects: [], source: source, limit: 0).isEmpty)
        XCTAssertLessThanOrEqual(search.windows(grid: grid, subjects: [], source: source).count, 36)
    }

    func testContextualPatternStudyNeedsAnIntactRunAndComparableModel() {
        let grid = LumaGrid { x, y in (x / 6 + y / 6) % 2 == 0 ? 0.85 : 0.15 }
        var base = search.proposal(.frame, grid: grid, subjects: [], source: source)
        let run = CGRect(x: 0.28, y: 0.25, width: 0.42, height: 0.50)
        base.evidence = [TechniqueEvidence(.pattern, 0.94, 0.8, [run])]
        let crop = Proposal(
            rect: CGRect(x: 0.17, y: 0.15, width: 0.66, height: 0.70), technique: .pattern,
            fit: 0.9, metrics: base.metrics, subjects: [], merit: base.merit - 0.1)
        let original = PhotoAssessment(
            metrics: base.metrics, subjects: [], learned: .init(overall: 0.60, utility: false))
        XCTAssertTrue(crop.isolatesPattern(from: base))
        XCTAssertNotNil(search.gain(crop, over: base, model: .init(overall: 0.58, utility: false), original: original))
        XCTAssertNil(search.gain(crop, over: base, model: .init(overall: 0.24, utility: false), original: original))
        base.evidence = [TechniqueEvidence(.pattern, 0.94, 0.8, [run.offsetBy(dx: -0.2, dy: 0)])]
        XCTAssertFalse(crop.isolatesPattern(from: base))
    }

    func testConservativeTrimRequiresAnActualImprovement() {
        var m = SceneMetrics()
        m.borderEnergy = 0.49
        m.balance = 0.52
        m.contrast = 0.13
        m.localContrast = 0.08
        var value = PhotoAssessment(metrics: m, subjects: [], learned: .init(overall: 0.30, utility: false))
        let trim = CGRect(x: 0, y: 0, width: 0.875, height: 1)
        value.considerTrim(trim, edge: "right", alternative: m)
        XCTAssertNil(value.action)
        m.balance = 0.78
        m.borderEnergy = 0.24
        value.considerTrim(trim, edge: "right", alternative: m)
        XCTAssertTrue(value.action?.contains("right") == true)
    }

    func testSingleColorAccentAndTextureBoundary() {
        let accent = LumaGrid(rgb: { x, y in
            if (24..<40).contains(x) && (24..<40).contains(y) { return SIMD3(0.8, 0.1, 0.02) }
            return SIMD3(repeating: 0.75)
        })
        XCTAssertTrue(features(accent).contains { $0.technique == .accent })
        let split = LumaGrid { x, y in x < 32 ? 0.32 : Double((x * 13 + y * 7) % 23) / 24 }
        XCTAssertTrue(features(split).contains { $0.technique == .surfaces })
    }

    #if DEBUG
    func testReportRoundTripAndMismatchedImage() throws {
        let image = try TestScene.draw()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        let report = try StageComparison(image: image, verdict: "Sample", advice: "", choices: [])
        try JSONEncoder().encode(report).write(to: url)
        XCTAssertEqual(try StageComparison.read(url, matching: image).verdict, "Sample")
        let different = try XCTUnwrap(image.cropping(to: CGRect(x: 0, y: 0, width: 400, height: 400)))
        XCTAssertThrowsError(try StageComparison.read(url, matching: different))
    }

    func testDiscoveryCapsTotalWorkAndSkipsMissingModel() throws {
        let image = try TestScene.draw()
        for limit in [0, 1, 2, 100] {
            var calls = 0
            let result = try XCTUnwrap(
                search.discover(image: image, subjects: [], source: source, explore: true, budget: limit) { _ in
                    calls += 1
                    return .init(overall: 0.4, utility: false)
                })
            XCTAssertLessThanOrEqual(result.trace.windows, 36)
            XCTAssertLessThanOrEqual(calls, 1 + min(4, limit))
            XCTAssertEqual(result.evaluated, calls - 1)
        }
        var attempts = 0
        _ = search.discover(image: image, subjects: [], source: source, explore: true, budget: 4) { _ in
            attempts += 1; return nil
        }
        XCTAssertEqual(attempts, 1)
    }
    #endif

    func testAlternatingReasonsCannotKeepAnOldStrengthAlive() {
        let grid = LumaGrid { x, _ in x % 8 < 4 ? 0.1 : 0.9 }
        let metrics = grid.measure(.frame)
        func sample(_ technique: Technique) -> PhotoAssessment {
            PhotoAssessment(metrics: metrics, subjects: [], learned: .init(overall: 0.8, utility: false),
                            evidence: [TechniqueEvidence(technique, 0.9, 0.9)])
        }
        var filter = VerdictFilter()
        filter.update(sample(.pattern))
        filter.update(sample(.pattern))
        XCTAssertEqual(filter.current?.strength?.technique, .pattern)
        filter.update(sample(.color))
        filter.update(sample(.contrast))
        filter.update(sample(.color))
        XCTAssertNil(filter.current)
        filter.update(sample(.color))
        XCTAssertEqual(filter.current?.strength?.technique, .color)
    }
}
