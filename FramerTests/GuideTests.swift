#if DEBUG
import XCTest
@testable import Framer

final class GuideTests: XCTestCase {
    private func idea(_ rect: CGRect = .frame) throws -> Opportunity {
        let image = try TestScene.draw()
        let size = CGSize(width: image.width, height: image.height)
        let grid = try XCTUnwrap(LumaGrid(image))
        let proposal = CandidateSearch().proposal(rect, grid: grid, subjects: [], source: size)
        return Opportunity(
            proposal: proposal, preview: try XCTUnwrap(image.cropping(to: rect.pixels(in: size))),
            assessment: PhotoAssessment(metrics: proposal.metrics, subjects: [], learned: nil), gain: 0)
    }

    func testProfileOnlyReordersNearTiesAndCannotReplacePin() throws {
        var profile = PhotographyProfile()
        for i in 0..<10 { profile.learn(PreferenceSignal(span: -1), now: Double(i * 100)) }
        func option(_ rect: CGRect, _ gain: Double) throws -> Opportunity {
            let item = try idea(rect)
            return Opportunity(proposal: item.proposal, preview: item.preview, assessment: item.assessment, gain: gain)
        }
        let wide = try option(.frame, 0.84)
        let close = try option(CGRect(x: 0.18, y: 0.18, width: 0.64, height: 0.64), 0.83)
        let baseline = [wide, close]
        XCTAssertEqual(PhotographyProfile().guide(baseline).first?.id, wide.id)
        XCTAssertEqual(profile.guide(baseline).first?.id, close.id)
        XCTAssertEqual(profile.guide([try option(.frame, 0.90), close]).last?.id, close.id)
        XCTAssertTrue(profile.guide([]).isEmpty)
        var session = GuideSession()
        session.pin(wide, zoom: 1)
        session.consider(profile.guide(baseline), zoom: 1, still: true)
        XCTAssertEqual(session.target?.item.id, wide.id)
        XCTAssertEqual(session.phase, .found)
    }

    func testChoicePersistsThroughLossAndOnlyExplicitSkipMovesOn() throws {
        let first = try idea()
        let next = try idea(CGRect(x: 0.40, y: 0.25, width: 0.55, height: 0.55))
        var session = GuideSession()
        session.consider([first], zoom: 1)
        XCTAssertEqual(session.phase, .searching)
        session.invalidate()
        session.consider([first], zoom: 1)
        XCTAssertNil(session.target)
        session.consider([first], zoom: 1)
        XCTAssertEqual(session.phase, .found)
        session.observe(.lost)
        session.consider([next], zoom: 1, still: true)
        XCTAssertEqual(session.phase, .lost)
        XCTAssertEqual(session.target?.item.id, first.id)
        session.skip()
        session.consider([try idea(), next], zoom: 1)
        session.consider([try idea(), next], zoom: 1)
        XCTAssertEqual(session.target?.item.id, next.id)
        session.skip()
        session.consider([next], zoom: 1)
        session.consider([first], zoom: 1)
        XCTAssertTrue(session.inviteScan)
        XCTAssertNil(session.target)
    }

    func testAchieveLoseReacquireCapture() throws {
        let shot = try idea()
        var session = GuideSession()
        session.pin(shot, zoom: 1)
        let target = try XCTUnwrap(session.target)
        let grid = try XCTUnwrap(LumaGrid(shot.preview))
        let centered = target.match(grid, zoom: 1)
        session.observe(centered)
        XCTAssertEqual(session.phase, .refining)
        session.observe(centered)
        XCTAssertEqual(session.phase, .ready)
        session.invalidate()
        XCTAssertEqual(session.phase, .lost)
        XCTAssertEqual(session.target?.item.id, shot.id)
        session.observe(centered)
        XCTAssertEqual(session.phase, .refining)
        session.observe(target.match(LumaGrid { _, _ in 0.5 }, zoom: 1))
        XCTAssertEqual(session.phase, .lost)
        session.observe(centered)
        XCTAssertEqual(session.phase, .refining)
        session.observe(centered)
        XCTAssertEqual(session.phase, .ready)
        session.capture()
        XCTAssertEqual(session.phase, .captured)
        XCTAssertNil(session.target)
    }

    func testRegistrationMeasuresPanAfterPartialLossAndRejectsWashedOutView() throws {
        let shot = try idea()
        let target = try XCTUnwrap(FramingTarget(shot, zoom: 1))
        let grid = try XCTUnwrap(LumaGrid(shot.preview))
        let shifted = LumaGrid { x, y in grid.values[y * 64 + max(0, x - 6)] }
        XCTAssertEqual(target.match(shifted, zoom: 1).cue, .right)
        let washed = LumaGrid { x, y in 0.5 + 0.54 * (grid.values[y * 64 + x] - 0.5) }
        XCTAssertEqual(target.match(washed, zoom: 1).cue, .lost)
        XCTAssertEqual(FramingTarget.instruction(for: CGRect(x: -0.06, y: -0.06, width: 1.12, height: 1.12)), .wider)
    }

    func testReversalsRequireConfirmationAndLossIsImmediate() {
        var filter = GuideFilter()
        let left = GuideMatch(region: .zero, cue: .left)
        let right = GuideMatch(region: .zero, cue: .right)
        filter.update(left)
        XCTAssertEqual(filter.match.cue, .left)
        filter.update(right)
        XCTAssertEqual(filter.match.cue, .checking)
        filter.update(right)
        XCTAssertEqual(filter.match.cue, .right)
        filter.update(.lost)
        XCTAssertNil(filter.match.region)
    }

    func testMotionCanSuspendSearchWithoutReportingACut() {
        let a = SceneSignature(samples: [120, 120, 120, 120])
        let b = SceneSignature(samples: [150, 90, 150, 90])
        XCTAssertFalse(a.differs(from: b))
        XCTAssertTrue(a.differs(from: b, motion: true))
        XCTAssertFalse(a.differs(from: SceneSignature(samples: [130, 130, 130, 130]), motion: true))
    }
}

extension GuideTests {
    func testDiagonalApproachFinishesOneAxisAndConfirmsRealReversal() {
        var filter = GuideFilter()
        func move(_ dx: Double, _ dy: Double) -> GuideMatch {
            let b = CGRect(x: 0.15 + dx, y: 0.15 + dy, width: 0.70, height: 0.70)
            return GuideMatch(region: b, cue: FramingTarget.instruction(for: b))
        }
        filter.update(move(0.12, 0.10))
        XCTAssertEqual(filter.match.cue, .right)
        filter.update(move(0.05, 0.10))
        XCTAssertEqual(filter.match.cue, .right)
        filter.update(move(0.01, 0.10))
        XCTAssertEqual(filter.match.cue, .down)
        filter.update(move(0, -0.05))
        XCTAssertEqual(filter.match.cue, .checking)
        filter.update(move(0, -0.04))
        XCTAssertEqual(filter.match.cue, .up)
        filter.update(move(0, 0))
        XCTAssertEqual(filter.match.cue, .tighter)
    }

    func testFaceMustStillBeVisibleEvenWithIdenticalBackground() throws {
        let image = try TestScene.draw()
        let grid = try XCTUnwrap(LumaGrid(image))
        let face = CompositionScorer().measure(
            CGRect(x: 0.33, y: 0.26, width: 0.15, height: 0.16), kind: .face, confidence: 1)
        let p = CandidateSearch().proposal(
            .frame, grid: grid, subjects: [face], source: CGSize(width: 900, height: 1200))
        let shot = Opportunity(
            proposal: p, preview: image,
            assessment: PhotoAssessment(metrics: p.metrics, subjects: [face], learned: nil), gain: 1)
        let target = try XCTUnwrap(FramingTarget(shot, zoom: 1))
        XCTAssertEqual(target.match(grid, zoom: 1).cue, .lost)
        XCTAssertEqual(target.match(grid, zoom: 1, faces: [face.box]).cue, .aligned)
        XCTAssertEqual(target.match(grid, zoom: 1, faces: [face.box.offsetBy(dx: 0.3, dy: 0)]).cue, .lost)
    }

    func testColorChangeCannotPassOnLuminanceAlone() throws {
        let shot = try idea()
        let grid = try XCTUnwrap(LumaGrid(shot.preview))
        let gray = LumaGrid(rgb: { x, y in SIMD3(repeating: grid.values[y * 64 + x]) })
        XCTAssertEqual(try XCTUnwrap(FramingTarget(shot, zoom: 1)).match(gray, zoom: 1).cue, .lost)
    }

    func testDialAcrossLensBoundaryPreservesPinAndRequiresFreshRegistration() throws {
        let scale = ZoomScale(bounds: 1...12, switchFactors: [2, 6], wideIndex: 1)
        let dial = ZoomDial(scale: scale)
        let shot = try idea(CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8))
        var session = GuideSession()
        session.pin(shot, zoom: 1.6)
        let target = try XCTUnwrap(session.target)
        let grid = try XCTUnwrap(LumaGrid(shot.preview))
        let aligned = dial.factor(from: 1.6, drag: -dial.offset(of: target.desiredZoom, from: 1.6))
        XCTAssertEqual(aligned, 2, accuracy: 1e-8)
        for _ in 0..<2 { session.observe(target.match(grid, zoom: aligned)) }
        XCTAssertEqual(session.phase, .ready)
        session.invalidate()
        let overzoom = dial.factor(from: aligned, drag: -ZoomDial.octave)
        session.observe(target.match(grid, zoom: overzoom))
        XCTAssertEqual(session.phase, .lost)
        session.consider([try idea()], zoom: overzoom, still: true)
        XCTAssertEqual(session.target?.item.id, shot.id)
        XCTAssertEqual(session.target?.initialZoom, 1.6)
        session.invalidate()
        session.observe(target.match(grid, zoom: aligned))
        XCTAssertEqual(session.phase, .refining)
        session.observe(target.match(grid, zoom: aligned))
        XCTAssertEqual(session.phase, .ready)
    }

    func testOpticsUseHardwareBoundsAndNativePresets() {
        let scale = ZoomScale(bounds: 1...10, switchFactors: [2, 6], wideIndex: 1, nativeCrops: [4])
        let limits = GuideOptics(zoom: scale.wide, bounds: scale.bounds, presets: scale.presets)
        XCTAssertTrue(limits.supports(0.5))
        XCTAssertEqual(scale.displayed(limits.zoom / 0.5), 2)
        XCTAssertFalse(limits.supports(0.48))
        XCTAssertFalse(GuideOptics(zoom: 1, bounds: 1...8, presets: [1]).supports(0.55))
        XCTAssertFalse(GuideOptics(zoom: 3, bounds: 1...4, presets: [1, 3]).supports(0.70))
    }

    func testProtectsWholeObjectsAndFacesEvenInDetailStudy() {
        let planner = GuidePlanner(optics: .preview)
        let view = CGRect(x: 0.18, y: 0.18, width: 0.64, height: 0.64)
        let large = CompositionScorer().measure(
            CGRect(x: 0.05, y: 0.05, width: 0.78, height: 0.85),
            kind: .salient, confidence: 0.9)
        let face = CompositionScorer().measure(
            CGRect(x: 0.11, y: 0.22, width: 0.18, height: 0.18),
            kind: .face, confidence: 0.9)
        XCTAssertFalse(planner.preserves(view, subjects: [large]))
        XCTAssertFalse(planner.preserves(view, subjects: [face], pattern: true))
        XCTAssertTrue(planner.preserves(.frame, subjects: [large, face]))
    }

    func testPlannerUsesOneCameraAspectAndKeepsBudgetWithoutAModel() throws {
        let image = try TestScene.draw()
        let subject = CompositionScorer().measure(
            CGRect(x: 0.31, y: 0.27, width: 0.18, height: 0.20),
            kind: .face, confidence: 1)
        var calls = 0
        let result = try XCTUnwrap(
            CandidateSearch().discover(
                image: image, subjects: [subject],
                source: CGSize(width: 900, height: 1200), explore: true, budget: 1, optics: .preview
            ) { _ in
                calls += 1
                return nil
            })
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(result.evaluated, 1)
        XCTAssertFalse(result.choices.isEmpty)
        for item in result.choices {
            XCTAssertEqual(item.rect.width, item.rect.height)
            XCTAssertTrue(item.rect.contains(subject.box))
            XCTAssertTrue(GuideOptics.preview.supports(item.rect.width))
            XCTAssertNotNil(item.idea)
        }
    }

    func testLocalLightAndShadowDoNotNeedSaliency() {
        for light in [true, false] {
            let grid = LumaGrid { x, y in
                let inside = (16..<32).contains(x) && (24..<40).contains(y)
                return inside == light ? 0.80 : 0.20
            }
            let regions = RegionalAnalysis(grid: grid, subjects: [], explore: true)
            XCTAssertTrue(regions.motifs.contains { $0.idea == (light ? .light : .shadow) })
        }
        XCTAssertTrue(RegionalAnalysis(grid: LumaGrid { _, _ in 0.5 }, subjects: [], explore: true).motifs.isEmpty)
    }

    func testCoachNeedsLocalEvidenceForPortraitLighting() {
        let face = CompositionScorer().measure(
            CGRect(x: 0.41, y: 0.28, width: 0.18, height: 0.19),
            kind: .face, confidence: 1)
        var metrics = SceneMetrics()
        metrics.brightness = 0.6
        metrics.subjectBrightness = 0.18
        metrics.subjectContrast = 0.42
        metrics.contrast = 0.15
        metrics.localContrast = 0.08
        let shaded = PhotoAssessment(metrics: metrics, subjects: [face], learned: nil)
        XCTAssertEqual(shaded.action, "Try more light on the face.")
        metrics.brightness = 0.20
        XCTAssertNil(PhotoAssessment(metrics: metrics, subjects: [face], learned: nil).action)
        metrics.subjectContrast = 0.02
        metrics.backgroundEdges = 0.22
        metrics.subjectEnergy = 0.10
        XCTAssertEqual(
            PhotoAssessment(metrics: metrics, subjects: [face], learned: nil).action,
            "Find a quieter backdrop for the face.")
        metrics.balance = 0.95
        let strong = PhotoAssessment(metrics: metrics, subjects: [face], learned: .init(overall: 0.94, utility: false))
        XCTAssertEqual(strong.verdict, .strong)
        XCTAssertNil(RecommendationEngine().coaching(strong, stableAngle: 5))
    }
}

extension GuideTests {
    func testIdenticalDistantMatchesAreAmbiguous() throws {
        let shot = try idea(CGRect(x: 0, y: 0, width: 0.5, height: 0.5))
        let target = try XCTUnwrap(FramingTarget(shot, zoom: 1))
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: 900, height: 1200, bitsPerComponent: 8,
                bytesPerRow: 3600, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        for x in [0, 450] {
            for y in [0, 600] {
                context.draw(shot.preview, in: CGRect(x: x, y: y, width: 450, height: 600))
            }
        }
        let grid = try XCTUnwrap(LumaGrid(try XCTUnwrap(context.makeImage())))
        XCTAssertEqual(target.match(grid, zoom: 1).cue, .lost)
    }

    func testReplayFollowsCuesToANewView() throws {
        let item = try idea(CGRect(x: 0.33, y: 0.28, width: 0.64, height: 0.64))
        var simulation = GuideSimulation(source: try TestScene.draw())
        let replay = try simulation.run(item)
        XCTAssertEqual(replay.phase, .ready)
        XCTAssertEqual(replay.path.first, GuideCue.right.rawValue)
        XCTAssertTrue(replay.path.contains(GuideCue.down.rawValue))
        XCTAssertTrue(replay.path.contains(GuideCue.tighter.rawValue))
        XCTAssertEqual(replay.path.last, GuideCue.aligned.rawValue)
        XCTAssertGreaterThan(replay.overlap, 0.87)
        XCTAssertLessThan(replay.overlap, 1)
        XCTAssertEqual(replay.image.width, 480)
        XCTAssertEqual(replay.image.height, 640)
    }

    func testPlannerCanPreferAReachableIdeaWithLowerModelScore() throws {
        let image = try TestScene.draw()
        let face = CompositionScorer().measure(
            CGRect(x: 0.31, y: 0.27, width: 0.18, height: 0.2), kind: .face, confidence: 1)
        let size = CGSize(width: image.width, height: image.height)
        let result = try XCTUnwrap(
            CandidateSearch().discover(
                image: image, subjects: [face], source: size,
                explore: true, budget: 4, optics: .preview
            ) { input in
                AestheticSignal(overall: input.width == image.width ? 0.55 : 0.45, utility: false)
            })
        XCTAssertEqual(result.choices.first?.idea, .portrait)
        XCTAssertEqual(result.choices.first?.assessment.learned?.overall, 0.45)
        let fixed = GuideOptics(zoom: 1, bounds: 1...1, presets: [1])
        let limited = try XCTUnwrap(
            CandidateSearch().discover(
                image: image, subjects: [face], source: size,
                explore: true, budget: 4, optics: fixed
            ) { _ in nil })
        XCTAssertEqual(limited.evaluated, 0)
        XCTAssertEqual(limited.choices.first?.rect, .frame)
    }
}

extension GuideTests {
    func testOneDimensionalPatternCannotConfirmVerticalAlignment() throws {
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: 640, height: 640, bitsPerComponent: 8,
                bytesPerRow: 2560, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        for i in 0..<16 {
            context.setFillColor(gray: i.isMultiple(of: 2) ? 0.2 : 0.8, alpha: 1)
            context.fill(CGRect(x: 40 * i, y: 0, width: 40, height: 640))
        }
        let image = try XCTUnwrap(context.makeImage())
        let grid = try XCTUnwrap(LumaGrid(image))
        let p = CandidateSearch().proposal(.frame, grid: grid, subjects: [], source: CGSize(width: 640, height: 640))
        let shot = Opportunity(
            proposal: p, preview: image,
            assessment: PhotoAssessment(metrics: p.metrics, subjects: [], learned: nil), gain: 1)
        let target = try XCTUnwrap(FramingTarget(shot, zoom: 1))
        XCTAssertEqual(target.match(grid, zoom: 1).cue, .lost)
    }
}
#endif
