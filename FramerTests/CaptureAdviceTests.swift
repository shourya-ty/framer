import XCTest
import AVFoundation
import ImageIO
import UniformTypeIdentifiers
@testable import Framer

final class CaptureAdviceTests: XCTestCase {
    private let advisor = CaptureAdvisor()
    private let camera = CaptureHardware(
        lensID: "wide", bounds: -2...2, autoExposure: true,
        continuousFocusPoint: CGPoint(x: 0.5, y: 0.5), iso: 100, seconds: 0.006)

    private func highlight(strong: Bool = false, intention: ShotIdea? = nil, bottom: Double = 0.42) -> CaptureEvidence {
        let grid = LumaGrid { x, y in
            if y < 14, (12..<52).contains(x) { return 0.995 }
            if y < 23 { return 0.84 }
            return bottom + (x.isMultiple(of: 4) ? 0.05 : 0)
        }
        return CaptureEvidence(grid: grid, subjects: [], strong: strong, intention: intention)
    }

    private func portrait(
        tone: Double, background: Double = 0.57, x: Double = 0.10,
        strong: Bool = false, intention: ShotIdea? = nil
    ) -> CaptureEvidence {
        let box = CGRect(x: x, y: 0.14, width: 0.21, height: 0.24)
        let face = CompositionScorer().measure(box, kind: .face, confidence: 0.96)
        let grid = LumaGrid { col, row in
            let p = CGPoint(x: (Double(col) + 0.5) / 64, y: (Double(row) + 0.5) / 64)
            let stripe = (col / 2 + row / 2).isMultiple(of: 2) ? 1.0 : -1.0
            return box.contains(p) ? tone + 0.02 * stripe : background + 0.10 * stripe
        }
        return CaptureEvidence(grid: grid, subjects: [face], strong: strong, intention: intention)
    }

    private func adjustment(
        _ evidence: CaptureEvidence, using input: CaptureHardware? = nil,
        focused: Bool = false
    ) -> CaptureAdjustment? {
        guard case .offer(let proposal) = advisor.assess(evidence, camera: input ?? camera, userFocused: focused)
        else { return nil }
        XCTAssertTrue(proposal.supported)
        XCTAssertFalse(proposal.tradeoff.isEmpty)
        return proposal.adjustment
    }

    func testBoundedHighlightProtectionRequiresForegroundHeadroom() {
        XCTAssertEqual(adjustment(highlight()), .bias(-0.5))
        var limited = camera
        limited.bounds = -0.25...1
        XCTAssertEqual(adjustment(highlight(), using: limited), .bias(-0.25))
        limited.bounds = -0.1...1
        XCTAssertNil(adjustment(highlight(), using: limited))
        XCTAssertNil(adjustment(highlight(bottom: 0.09)))
        XCTAssertNil(adjustment(highlight(bottom: 0.9)))
    }

    func testNoCorrectionForStrongLightStudySilhouetteOrHighKey() {
        XCTAssertNil(adjustment(highlight(strong: true)))
        XCTAssertNil(adjustment(highlight(intention: .light)))
        XCTAssertNil(adjustment(portrait(tone: 0.18, intention: .shadow)))
        XCTAssertNil(adjustment(highlight(bottom: 0.92)))
        let night = LumaGrid { x, y in (x + y).isMultiple(of: 8) ? 0.50 : 0.045 }
        XCTAssertNil(adjustment(CaptureEvidence(grid: night, subjects: [], strong: false)))
    }

    func testWarmAndCoolColorAloneNeverTriggerAnAdjustment() {
        for sign in [-1.0, 1.0] {
            let grid = LumaGrid(rgb: { x, _ in
                SIMD3(0.5 + 0.25 * sign, x < 22 ? 0.32 : 0.62, 0.5 - 0.25 * sign)
            })
            let reading = CaptureEvidence(grid: grid, subjects: [], strong: false)
            XCTAssertGreaterThan(abs(reading.warmth), 0.4)
            XCTAssertNil(adjustment(reading))
        }
    }

    func testBacklitFaceTakesPriorityOverFocusAndRespectsHighlights() {
        XCTAssertEqual(adjustment(portrait(tone: 0.18)), .bias(0.4))
        var limited = camera
        limited.bounds = -1...0.25
        XCTAssertEqual(adjustment(portrait(tone: 0.18), using: limited), .bias(0.25))
        XCTAssertNil(adjustment(portrait(tone: 0.18, background: 0.90), focused: true))
        XCTAssertNil(adjustment(portrait(tone: 0.18, strong: true)))
    }

    func testFocusRequiresSuitableHardwareAndRespectsTap() throws {
        let reading = portrait(tone: 0.54)
        XCTAssertEqual(adjustment(reading), .focus(try XCTUnwrap(reading.subject?.center)))
        XCTAssertNil(adjustment(reading, focused: true))
        var fixed = camera
        fixed.continuousFocusPoint = nil
        XCTAssertNil(adjustment(reading, using: fixed))
        fixed.continuousFocusPoint = reading.subject?.center
        XCTAssertNil(adjustment(reading, using: fixed))
    }

    func testManualBiasFlashLowLightAndUnavailableModes() {
        var input = camera
        input.flashPossible = true
        XCTAssertNil(adjustment(highlight(), using: input))
        input.flashPossible = false
        input.bias = 0.7
        XCTAssertNil(adjustment(highlight(), using: input))
        input.bias = 0
        input.seconds = 0.1
        XCTAssertNil(adjustment(highlight(), using: input))
        input.seconds = 0.01
        input.iso = 1800
        XCTAssertNil(adjustment(highlight(), using: input))
        XCTAssertNil(adjustment(highlight(), using: CaptureHardware()))
        XCTAssertNil(input.limitedBias(.nan))
        XCTAssertNil(input.limitedBias(.infinity))
        input.autoExposure = false
        XCTAssertFalse(input.supports(.bias(0.5)))
    }

    func testProposalExpiresWhenTheFaceMovesOrDisappears() throws {
        let reading = portrait(tone: 0.2)
        guard case .offer(let offer) = advisor.assess(reading, camera: camera) else {
            return XCTFail("Expected a portrait proposal")
        }
        XCTAssertTrue(offer.stillApplies(to: [try XCTUnwrap(reading.subject)]))
        XCTAssertFalse(offer.stillApplies(to: []))
        XCTAssertFalse(offer.stillApplies(to: [try XCTUnwrap(portrait(tone: 0.2, x: 0.6).subject)]))
    }

    func testAgreementAndStaleEvidence() {
        var filter = CaptureAdviceFilter()
        let bright = highlight()
        filter.update(bright, camera: camera, userFocused: false)
        XCTAssertNil(filter.offer)
        filter.update(bright, camera: camera, userFocused: false)
        XCTAssertNotNil(filter.offer)
        var lens = camera
        lens.lensID = "tele"
        filter.update(bright, camera: lens, userFocused: false)
        XCTAssertNil(filter.offer)
        filter.update(bright, camera: lens, userFocused: false)
        XCTAssertNotNil(filter.offer)
        filter.update(highlight(bottom: 0.1), camera: lens, userFocused: false)
        XCTAssertNil(filter.offer)
        XCTAssertNotNil(filter.explanation)
        lens.adjusting = true
        filter.update(bright, camera: lens, userFocused: false)
        XCTAssertTrue(filter.checking)
        XCTAssertNil(filter.offer)
    }

    func testSubjectMovementDefersAndRequiresFreshAgreement() {
        var filter = CaptureAdviceFilter()
        filter.update(portrait(tone: 0.18), camera: camera, userFocused: false)
        let moved = portrait(tone: 0.18, x: 0.26)
        filter.update(moved, camera: camera, userFocused: false)
        XCTAssertTrue(filter.subjectMoving)
        XCTAssertNil(filter.offer)
        filter.update(moved, camera: camera, userFocused: false)
        XCTAssertNil(filter.offer)
        filter.update(moved, camera: camera, userFocused: false)
        XCTAssertNotNil(filter.offer)
    }

    func testExposureTransactionUsesReadbackAndRejectsStaleUndo() {
        var controls = CameraControls()
        controls.device.id = "wide"
        controls.device.autoExposure = true
        controls.exposure = -1...1
        let change = CameraChange(lensID: "wide", from: .bias(0), to: .bias(-0.5))
        XCTAssertTrue(change.allowed(on: controls))
        XCTAssertFalse(change.reversed.allowed(on: controls))
        controls.bias = -0.5
        XCTAssertTrue(change.reversed.allowed(on: controls))
        XCTAssertEqual(change.reversed.to, .bias(0))
        controls.bias = -0.2
        XCTAssertFalse(change.reversed.allowed(on: controls))
        controls.bias = 0
        controls.exposure = -0.2...0.2
        XCTAssertFalse(change.allowed(on: controls))
        controls.device.id = "tele"
        controls.exposure = -1...1
        XCTAssertFalse(change.allowed(on: controls))
    }

    func testFocusTransactionRequiresContinuousFocusAndValidCoordinates() {
        var controls = CameraControls()
        let old = CGPoint(x: 0.5, y: 0.5), next = CGPoint(x: 0.8, y: 0.34)
        let change = CameraChange(lensID: "", from: .focus(old), to: .focus(next))
        XCTAssertFalse(change.allowed(on: controls))
        controls.device.focusPoint = old
        XCTAssertTrue(change.allowed(on: controls))
        XCTAssertFalse(
            CameraChange(lensID: "", from: .focus(old), to: .focus(CGPoint(x: -1, y: 0))).allowed(on: controls))
        controls.device.focusPoint = next
        XCTAssertTrue(change.reversed.allowed(on: controls))
        XCTAssertEqual(change.reversed.to, .focus(old))
    }

    #if DEBUG
    @MainActor
    func testEvaluatorOnlyProducesSettingsEvidenceForCoachOrAlignedGuide() async throws {
        let actor = PhotoEvaluator()
        let image = try TestScene.draw()
        let size = CGSize(width: 900, height: 1200)
        let p = CandidateSearch().proposal(.frame, grid: try XCTUnwrap(LumaGrid(image)), subjects: [], source: size)
        let item = Opportunity(
            proposal: p, preview: image,
            assessment: PhotoAssessment(metrics: p.metrics, subjects: [], learned: nil), gain: 1)
        let target = try XCTUnwrap(FramingTarget(item, zoom: 1))
        let coach = await actor.evaluate(
            image: image, subjects: [], source: size, mode: .coach,
            budget: 0, target: nil, zoom: 1)
        XCTAssertNotNil(coach?.evidence)
        let searching = await actor.evaluate(
            image: image, subjects: [], source: size, mode: .guide,
            budget: 0, target: nil, zoom: 1)
        XCTAssertNil(searching?.evidence)
        let lost = await actor.evaluate(
            image: image, subjects: [], source: size, mode: .guide,
            budget: 0, target: target, zoom: 4)
        XCTAssertNil(lost?.evidence)
        let aligned = await actor.evaluate(
            image: image, subjects: [], source: size, mode: .guide,
            budget: 0, target: target, zoom: 1)
        XCTAssertNotNil(aligned?.evidence)
        let off = await actor.evaluate(
            image: image, subjects: [], source: size, mode: .photo,
            budget: 0, target: nil, zoom: 1)
        XCTAssertNil(off)
    }

    func testLensHandoffRechecksPreviouslyReachableZoom() throws {
        let image = try TestScene.draw()
        let grid = try XCTUnwrap(LumaGrid(image))
        let p = CandidateSearch().proposal(
            CGRect(x: 0.2, y: 0.2, width: 0.60, height: 0.60), grid: grid,
            subjects: [], source: CGSize(width: 900, height: 1200))
        let shot = Opportunity(
            proposal: p, preview: image,
            assessment: PhotoAssessment(metrics: p.metrics, subjects: [], learned: nil), gain: 1)
        let target = try XCTUnwrap(FramingTarget(shot, zoom: 1))
        var controls = CameraControls()
        controls.scale = ZoomScale(bounds: 1...4, nativeCrops: [1.5])
        XCTAssertTrue(controls.canReach(target))
        controls.scale = ZoomScale(bounds: 1...1.5)
        XCTAssertFalse(controls.canReach(target))
        controls.scale = ZoomScale(bounds: 1...4)
        XCTAssertFalse(controls.canReach(target))
    }

    func testPhotometricRecheckPreservesGuideAndNeedsNewMatches() throws {
        let image = try TestScene.draw()
        let grid = try XCTUnwrap(LumaGrid(image))
        let p = CandidateSearch().proposal(.frame, grid: grid, subjects: [], source: CGSize(width: 900, height: 1200))
        let shot = Opportunity(
            proposal: p, preview: image,
            assessment: PhotoAssessment(metrics: p.metrics, subjects: [], learned: nil), gain: 1)
        var session = GuideSession()
        session.pin(shot, zoom: 1)
        let matched = try XCTUnwrap(session.target?.match(grid, zoom: 1))
        session.observe(matched)
        session.observe(matched)
        XCTAssertEqual(session.phase, .ready)
        session.recheckSettings()
        XCTAssertEqual(session.phase, .refining)
        XCTAssertEqual(session.target?.item.id, shot.id)
        XCTAssertNil(session.alignment.region)
        let brighter = LumaGrid { x, y in min(1, grid.values[y * 64 + x] + 0.06) }
        let fresh = try XCTUnwrap(session.target?.match(brighter, zoom: 1))
        session.observe(fresh)
        XCTAssertNotEqual(session.phase, .ready)
        session.observe(fresh)
        XCTAssertEqual(session.phase, .ready)
    }

    func testReadActualEncodedTagsAndKeepOriginalBytes() throws {
        let image = try TestScene.draw()
        let data = NSMutableData()
        let out = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        let tags: [CFString: Any] = [
            kCGImagePropertyExifISOSpeedRatings: [250], kCGImagePropertyExifExposureTime: 0.01,
            kCGImagePropertyExifExposureBiasValue: -0.5,
        ]
        CGImageDestinationAddImage(out, image, [kCGImagePropertyExifDictionary: tags] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(out))
        let photo = try ReviewPhoto(data: data as Data)
        XCTAssertEqual(photo.original, data as Data)
        XCTAssertEqual(photo.metadata.iso, 250)
        XCTAssertEqual(try XCTUnwrap(photo.metadata.seconds), 0.01, accuracy: 0.0001)
        XCTAssertEqual(photo.metadata.bias, -0.5)
        XCTAssertNotEqual(photo.metadata.biasReport(comparedWith: 0), photo.metadata.biasReport(comparedWith: -0.5))
    }
    #endif
}
