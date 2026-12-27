import XCTest
@testable import Framer

final class DiscoveryTests: XCTestCase {
    private let source = CGSize(width: 900, height: 1200)
    private let search = CandidateSearch()
    private let stripes = LumaGrid { x, y in
        let column = min(x, 63 - x) / 4
        let row = min(y, 63 - y) / 4
        return (column + row).isMultiple(of: 2) ? 0.1 : 0.9
    }

    private func subject(_ rect: CGRect, face: Bool = false) -> Placement {
        CompositionScorer().measure(rect, kind: face ? .face : .salient, confidence: 0.9)
    }

    func testFlatImageHasNoEvidenceEvenWithHighModelSignal() {
        let grid = LumaGrid { _, _ in 0.1 }
        let metrics = grid.measure(.frame)
        XCTAssertFalse(metrics.hasStructure)
        let assessment = PhotoAssessment(metrics: metrics, subjects: [], learned: .init(overall: 1, utility: false))
        XCTAssertEqual(assessment.verdict, .uncertain)
        XCTAssertTrue(search.shortlist(grid: grid, subjects: [], source: source, limit: 4).isEmpty)
    }

    func testPatternsAndSymmetryWithoutSubjects() {
        let metrics = stripes.measure(.frame)
        XCTAssertGreaterThan(metrics.symmetry, 0.95)
        XCTAssertGreaterThan(metrics.repetition, 0.65)
        XCTAssertGreaterThan(metrics.verticalEdges, 0.4)
        XCTAssertGreaterThan(metrics.horizontalEdges, 0.4)
        XCTAssertEqual(PhotoAssessment(metrics: metrics, subjects: [], learned: nil).verdict, .strong)
        let options = search.shortlist(grid: stripes, subjects: [], source: source, limit: 100)
        XCTAssertFalse(options.isEmpty)
        XCTAssertLessThanOrEqual(options.count, 4)
        for (i, a) in options.enumerated() {
            for b in options.dropFirst(i + 1) { XCTAssertLessThanOrEqual(a.rect.iou(b.rect), search.overlapLimit) }
        }
    }

    func testUtilityAndDarknessAreNotArtisticPenalties() {
        var m = stripes.measure(.frame)
        let normal = PhotoAssessment(metrics: m, subjects: [], learned: .init(overall: 0.5, utility: false))
        m.brightness = 0.08
        m.shadows = 0.70
        m.fineDetail = 0.01
        let dark = PhotoAssessment(metrics: m, subjects: [], learned: .init(overall: 0.5, utility: true))
        XCTAssertEqual(normal.verdict, dark.verdict)
        XCTAssertEqual(normal.appeal, dark.appeal)
        XCTAssertNotEqual(normal.metrics.shadows, dark.metrics.shadows)
    }

    func testAnEdgePatchDoesNotOverrideStrongCloseUp() {
        let p = subject(CGRect(x: 0, y: 0.4, width: 0.12, height: 0.2))
        let model = AestheticSignal(overall: 0.85, utility: false)
        let result = PhotoAssessment(metrics: stripes.measure(.frame), subjects: [p], learned: model)
        XCTAssertEqual(result.framingRisk, 0)
        XCTAssertEqual(result.verdict, .strong)
        let face = subject(p.box, face: true)
        XCTAssertGreaterThan(PhotoAssessment(metrics: result.metrics, subjects: [face], learned: model).framingRisk, 0)
    }

    func testCrowdingRequiresSeparatedEvidence() {
        var m = stripes.measure(.frame)
        m.repetition = 0
        m.leftRight = 0
        m.topBottom = 0
        m.backgroundEdges = 0.2
        m.borderEnergy = 0.4
        let people = [0.0, 0.4, 0.75].map { subject(CGRect(x: $0, y: 0.2, width: 0.18, height: 0.21)) }
        let assessment = PhotoAssessment(metrics: m, subjects: people, learned: nil)
        XCTAssertEqual(assessment.verdict, .improve)
        XCTAssertEqual(assessment.competingRegions, 2)
        XCTAssertNotNil(assessment.saliencyCenter)
    }

    func testBoundariesPreservationAndEstimatedResolution() {
        let face = subject(CGRect(x: 0.36, y: 0.3, width: 0.22, height: 0.2), face: true)
        XCTAssertFalse(search.valid(CGRect(x: -0.02, y: 0, width: 0.8, height: 0.8), source: source, subjects: []))
        XCTAssertFalse(search.valid(CGRect(x: 0, y: 0, width: 0.45, height: 1), source: source, subjects: [face]))
        XCTAssertFalse(search.valid(CGRect(x: 0, y: 0, width: 0.3, height: 0.4), source: source, subjects: []))
        XCTAssertFalse(search.valid(.frame, source: CGSize(width: 150, height: 200), subjects: []))
        XCTAssertTrue(search.valid(.frame, source: source, subjects: [face]))
        let boxes = search.windows(grid: stripes, subjects: Array(repeating: face, count: 100), source: source)
        XCTAssertLessThanOrEqual(boxes.count, CandidateSearch.maximumWindows)
        XCTAssertTrue(boxes.allSatisfy { search.valid($0, source: source, subjects: [face]) })
    }

    func testEquivalentCompositionNeedsAnImprovement() {
        let base = search.proposal(.frame, grid: stripes, subjects: [], source: source)
        let original = PhotoAssessment(metrics: base.metrics, subjects: [], learned: nil)
        XCTAssertNil(search.gain(base, over: base, model: nil, original: original))
    }

    func testStrongOriginalResistsTidierGeometryThatLosesContext() {
        let base = search.proposal(.frame, grid: stripes, subjects: [], source: source)
        let original = PhotoAssessment(metrics: base.metrics, subjects: [],
                                       learned: .init(overall: 0.62, utility: false))
        XCTAssertEqual(original.verdict, .strong)
        let crop = Proposal(rect: CGRect(x: 0.1, y: 0, width: 0.8, height: 0.8),
                            technique: .thirds, fit: 1, metrics: base.metrics, subjects: [],
                            merit: base.merit + 0.20)
        XCTAssertNil(search.gain(crop, over: base, model: .init(overall: 0.43, utility: false), original: original))
        XCTAssertNotNil(search.gain(crop, over: base, model: .init(overall: 0.7, utility: false), original: original))
    }

    func testVerdictConfirmationAndLoss() {
        let strong = PhotoAssessment(metrics: stripes.measure(.frame), subjects: [], learned: nil)
        let edge = subject(CGRect(x: 0, y: 0.2, width: 0.2, height: 0.2), face: true)
        let other = PhotoAssessment(metrics: strong.metrics, subjects: [edge], learned: nil)
        var filter = VerdictFilter()
        filter.update(strong)
        XCTAssertNil(filter.current)
        filter.update(strong)
        filter.update(other)
        filter.update(other)
        XCTAssertEqual(filter.current?.verdict, .strong)
        filter.update(other)
        XCTAssertEqual(filter.current?.verdict, .promising)
        filter.update(PhotoAssessment(metrics: SceneMetrics(), subjects: [], learned: nil))
        XCTAssertNil(filter.current)
    }

    func testBudgetAndModes() {
        var budget = AssessmentBudget()
        XCTAssertEqual(budget.interval, 1)
        XCTAssertEqual(budget.crops, 4)
        budget.completed(in: 0.8)
        XCTAssertEqual(budget.crops, 1)
        XCTAssertGreaterThan(budget.interval, 1)
        for _ in 0..<12 { budget.completed(in: 0.03) }
        XCTAssertEqual(budget.crops, 4)
        XCTAssertFalse(CameraMode.photo.analyzes)
        XCTAssertTrue(CameraMode.coach.analyzes)
        XCTAssertTrue(CameraMode.explore.analyzes)
    }

    func testMeasurableInstructions() {
        func cue(_ x: Double, _ y: Double, _ side: Double) -> GuideCue {
            FramingTarget.instruction(for: CGRect(x: x - side/2, y: y - side/2, width: side, height: side))
        }
        XCTAssertEqual(cue(0.3, 0.5, 0.5), .left)
        XCTAssertEqual(cue(0.7, 0.5, 0.5), .right)
        XCTAssertEqual(cue(0.5, 0.3, 0.5), .up)
        XCTAssertEqual(cue(0.5, 0.7, 0.5), .down)
        XCTAssertEqual(cue(0.5, 0.5, 0.6), .tighter)
        XCTAssertEqual(cue(0.5, 0.5, 1), .aligned)
    }

    #if DEBUG
    private func opportunity(_ rect: CGRect, gain: Double) throws -> Opportunity {
        let p = search.proposal(rect, grid: stripes, subjects: [], source: source)
        let image = try TestScene.draw()
        let crop = try XCTUnwrap(image.cropping(to: rect.pixels(in: source)))
        return Opportunity(proposal: p, preview: crop,
                           assessment: PhotoAssessment(metrics: p.metrics, subjects: [], learned: nil), gain: gain)
    }

    func testCandidateIdentityAndRankRequireConfirmation() throws {
        let a = try opportunity(CGRect(x: 0, y: 0, width: 0.5, height: 0.5), gain: 0.12)
        var b = try opportunity(CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5), gain: 0.10)
        var filter = OpportunityFilter()
        filter.update([a, b])
        XCTAssertTrue(filter.choices.isEmpty)
        filter.update([a, b])
        let originalID = try XCTUnwrap(filter.choices.first?.id)
        b = try opportunity(b.rect, gain: 0.24)
        filter.update([b, a])
        XCTAssertEqual(filter.choices.first?.id, originalID)
        filter.update([b, a])
        XCTAssertEqual(filter.choices.last?.id, originalID)
        filter.update([])
        XCTAssertTrue(filter.choices.isEmpty)
    }

    func testGuideRequiresMatchingContentAfterZoom() throws {
        let item = try opportunity(CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5), gain: 0.15)
        let target = try XCTUnwrap(FramingTarget(item, zoom: 2))
        XCTAssertEqual(target.desiredZoom, 4)
        let observed = try XCTUnwrap(LumaGrid(item.preview))
        let match = target.match(observed, zoom: 4)
        XCTAssertEqual(match.cue, .aligned)
        var filter = GuideFilter()
        filter.update(match)
        XCTAssertNotEqual(filter.match.cue, .aligned)
        filter.update(match)
        XCTAssertEqual(filter.match.cue, .aligned)
        filter.update(target.match(stripes, zoom: 4))
        XCTAssertEqual(filter.match.cue, .lost)
        XCTAssertNil(filter.match.region)
    }

    func testOffCenterGuideRequestsPanBeforeZoom() throws {
        let item = try opportunity(CGRect(x: 0.40, y: 0.25, width: 0.55, height: 0.55), gain: 0.14)
        let target = try XCTUnwrap(FramingTarget(item, zoom: 1))
        let scene = try XCTUnwrap(LumaGrid(TestScene.draw()))
        XCTAssertEqual(target.match(scene, zoom: 1).cue, .right)
        XCTAssertEqual(target.match(scene, zoom: 3).cue, .lost)
    }

    func testGridUsesSameTopLeftOriginAsPreviewCrop() throws {
        let image = try TestScene.draw()
        let grid = try XCTUnwrap(LumaGrid(image))
        for y in [0.0, 0.75] {
            let region = CGRect(x: 0.1, y: y, width: 0.4, height: 0.25)
            let crop = try XCTUnwrap(image.cropping(to: region.pixels(in: source)))
            let pixels = try XCTUnwrap(LumaGrid(crop))
            XCTAssertEqual(grid.measure(region).brightness, pixels.measure(.frame).brightness, accuracy: 0.025)
        }
    }

    func testShortlistUsesActualCropsAndStopsAtBudget() throws {
        let image = try TestScene.draw()
        var sizes: [Int] = []
        let result = try XCTUnwrap(search.discover(image: image, subjects: [], source: source, explore: true, budget: 2) {
            sizes.append($0.width * $0.height)
            return AestheticSignal(overall: 0.3, utility: false)
        })
        XCTAssertEqual(sizes.first, image.width * image.height)
        XCTAssertGreaterThan(sizes.count, 1)
        XCTAssertLessThanOrEqual(sizes.count, 3)
        XCTAssertTrue(sizes.dropFirst().allSatisfy { $0 < image.width * image.height })
        XCTAssertLessThanOrEqual(result.choices.count, 3)
    }

    func testModeTransitionsAndFallback() async throws {
        let worker = PhotoEvaluator()
        let image = try TestScene.draw()
        for mode in [CameraMode.coach, .explore, .photo] {
            let result = await worker.evaluate(image: image, subjects: [], source: source,
                                               mode: mode, budget: 2, target: nil, zoom: 1)
            if mode == .photo { XCTAssertNil(result); continue }
            guard case .discovery(let output) = result else { return XCTFail("Missing assessment") }
            if mode == .coach { XCTAssertEqual(output.evaluated, 0); XCTAssertTrue(output.choices.isEmpty) }
            else { XCTAssertLessThanOrEqual(output.evaluated, 2) }
        }
        let fallback = search.discover(image: image, subjects: [], source: source, explore: true, budget: 2) { _ in nil }
        XCTAssertNil(fallback?.original.learned)
        XCTAssertEqual(fallback?.requests, 0)
    }

    @MainActor
    func testModeChangeClearsPinnedGuideAndViewportChangeRequiresReacquisition() throws {
        let model = CameraViewModel()
        let item = try opportunity(CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6), gain: 0.15)
        XCTAssertEqual(model.mode, .coach)
        model.mode = .explore
        model.select(item)
        XCTAssertEqual(model.target?.item.id, item.id)
        XCTAssertEqual(model.alignment.region, item.rect)
        model.viewport = CGSize(width: 300, height: 400)
        XCTAssertEqual(model.target?.item.id, item.id)
        XCTAssertNil(model.alignment.region)
        XCTAssertEqual(model.alignment.cue, .lost)
        model.mode = .photo
        XCTAssertNil(model.target)
        XCTAssertNil(model.verdict)
        XCTAssertTrue(model.choices.isEmpty)
        model.mode = .explore
        XCTAssertNil(model.target)
    }
    #endif
}
