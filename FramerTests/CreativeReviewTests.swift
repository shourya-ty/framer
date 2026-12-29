import XCTest
import ImageIO
import UniformTypeIdentifiers
@testable import Framer

final class CreativeReviewTests: XCTestCase {
    private func sample(_ width: Double = 0.45, face: Bool = false) -> EditEvidence {
        let grid = LumaGrid(rgb: { x, y in
            let v = 0.2 + width * Double((x / 4 + 3 * (y / 4)) % 7) / 6
            return SIMD3(v + 0.068, v, v - 0.03)
        })
        let subjects =
            face
            ? [
                CompositionScorer().measure(
                    CGRect(x: 0.2, y: 0.2, width: 0.3, height: 0.3),
                    kind: .face, confidence: 0.95)
            ] : []
        let photo = PhotoAssessment(
            metrics: grid.measure(.frame, subject: subjects.first?.box),
            subjects: subjects, learned: AestheticSignal(overall: 0.8, utility: false),
            evidence: [])
        return EditEvidence(photo: photo, grid: grid, subjects: subjects)
    }

    private func ideas(_ input: EditEvidence, _ intent: PhotoIntent = PhotoIntent()) -> [EditSuggestion] {
        StyleAdvisor.candidates(input, intent: intent).map(\.idea)
    }

    func testStrongOriginalHasCreativeOptionsWithoutCorrectivePrompt() {
        let input = sample()
        XCTAssertEqual(input.photo.verdict, .strong)
        XCTAssertTrue(EditAdvisor.proposals(input, intent: PhotoIntent()).isEmpty)
        let directions = ideas(input)
        XCTAssertFalse(directions.isEmpty)
        XCTAssertTrue(directions.allSatisfy { !$0.goal.corrective && !$0.changesFrame })
        XCTAssertTrue(directions.contains { $0.goal == .mono })
        XCTAssertTrue(EditSuggestion.Goal.level.corrective)
    }

    func testStylesTrackActualTonalSpreadAndFacePresence() throws {
        let softer = ideas(sample()), deeper = ideas(sample(0.64))
        let film = try XCTUnwrap(softer.first { $0.goal == .film })
        XCTAssertNotEqual(film.recipe, deeper.first { $0.goal == .film }?.recipe)
        let look = try XCTUnwrap(deeper.first { $0.goal == .cinematic })
        let portrait = ideas(sample(0.64, face: true))
        let restrained = try XCTUnwrap(portrait.first { $0.goal == .cinematic })
        XCTAssertLessThan(abs(restrained.recipe[.highlights]), abs(look.recipe[.highlights]))
        XCTAssertFalse(portrait.contains { [.vibrant, .moody, .mono].contains($0.goal) })
        XCTAssertTrue(portrait.allSatisfy { $0.recipe[.warmth] == 0 })
    }

    func testGuideAndManualExposureConstrainCreativePlans() {
        for intent in [
            PhotoIntent(guided: true, idea: .color), PhotoIntent(guided: true, idea: .shadow),
            PhotoIntent(guided: true, idea: .symmetry),
        ] {
            let plans = ideas(sample(), intent)
            XCTAssertFalse(plans.contains { $0.goal == .mono || $0.changesFrame })
            if intent.idea == .shadow { XCTAssertTrue(plans.allSatisfy { $0.recipe[.shadows] <= 0 }) }
        }
        for bias in [-0.3, 0.4] {
            let plans = ideas(sample(), PhotoIntent(bias: bias))
            XCTAssertTrue(plans.allSatisfy { $0.recipe[.exposure] == 0 && $0.recipe[.shadows] == 0 })
        }
    }

    func testClippingAndDuplicateRejections() {
        let a = sample()
        XCTAssertEqual(StyleAdvisor.distance(a.grid, a.grid), 0)
        XCTAssertEqual(
            StyleAdvisor.rejection(.natural, before: a, after: a.grid, intent: PhotoIntent()),
            "too close to original")
        for value in [0.0, 1.0] {
            let clipped = LumaGrid(rgb: { x, y in
                x < 6 ? SIMD3(repeating: value) : a.grid.colors[y * 64 + x]
            })
            let reason = StyleAdvisor.rejection(.cinematic, before: a, after: clipped, intent: PhotoIntent())
            XCTAssertTrue(reason?.contains("clipping") == true)
        }
    }

    func testIntensityUsesExactEndpointsAndBounds() throws {
        let idea = try XCTUnwrap(ideas(sample()).first { $0.goal == .mono })
        var recipe = EditRecipe().selecting(idea)
        recipe.setAmount(-1)
        XCTAssertTrue(recipe.isOriginal)
        recipe.setAmount(0.5)
        XCTAssertEqual(recipe[.saturation], -50)
        recipe.setAmount(.nan)
        XCTAssertEqual(recipe.amount, 0.5)
        recipe.setAmount(4)
        for control in EditControl.allCases { XCTAssertEqual(recipe[control], idea.recipe[control]) }
    }

    func testManualOverridesSurviveSwitchAndUndo() throws {
        var history = EditHistory()
        let first = try XCTUnwrap(ideas(sample()).first)
        let second = try XCTUnwrap(ideas(sample()).first { $0.goal == .film })
        history.adjust(.left, to: 10)
        history.apply(history.current.selecting(first))
        history.adjust(.highlights, to: 0)
        history.apply(history.current.selecting(second))
        history.beginDrag()
        history.intensity(0.7)
        history.intensity(0.45)
        history.endDrag()
        XCTAssertEqual(history.current[.left], 10)
        XCTAssertEqual(history.current[.highlights], 0)
        history.undo()
        XCTAssertEqual(history.current.amount, 1)
        history.undo()
        XCTAssertEqual(history.current.style, first.goal)
        history.redo()
        XCTAssertEqual(history.current.style, second.goal)
        history.reset()
        XCTAssertFalse(history.current.hasOverrides)
        XCTAssertNil(history.current.style)
    }

    #if DEBUG
    private func fixture() throws -> ReviewPhoto {
        let bytes = NSMutableData()
        let output = try XCTUnwrap(CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(output, try TestScene.draw(), nil)
        XCTAssertTrue(CGImageDestinationFinalize(output))
        return try ReviewPhoto(data: bytes as Data)
    }

    func testBoundedEvaluationAndDistinctSurvivors() throws {
        let photo = try fixture()
        var calls = 0
        let report = try StyleAdvisor.evaluate(photo.preview, intent: PhotoIntent()) { image in
            calls += 1
            XCTAssertLessThanOrEqual(max(image.width, image.height), 640)
            return AestheticSignal(overall: calls == 1 ? 0.9 : -0.9, utility: false)
        }
        XCTAssertLessThanOrEqual(calls, 6)
        XCTAssertLessThanOrEqual(report.evaluated, 9)
        XCTAssertNil(report.recommendation)
        XCTAssertFalse(report.options.isEmpty)
        var grids: [LumaGrid] = []
        let small = try PhotoRenderer.resized(photo.preview, limit: 640)
        for idea in report.options {
            let grid = try XCTUnwrap(LumaGrid(PhotoRenderer.render(small, recipe: idea.recipe)))
            XCTAssertTrue(grids.allSatisfy { StyleAdvisor.distance($0, grid) >= 0.014 })
            grids.append(grid)
        }
    }

    func testStylePreviewAndFullExportShareAmount() throws {
        let photo = try fixture()
        let idea = try XCTUnwrap(ideas(sample()).first { $0.goal == .cinematic })
        var recipe = EditRecipe().selecting(idea)
        recipe.setAmount(0)
        XCTAssertTrue(try PhotoRenderer.render(photo.preview, recipe: recipe) === photo.preview)
        recipe.setAmount(0.65)
        let preview = try PhotoRenderer.render(PhotoRenderer.resized(photo.preview, limit: 640), recipe: recipe)
        let data = try PhotoExport.jpeg(original: photo.original, recipe: recipe)
        let reread = try ReviewPhoto(data: data)
        XCTAssertEqual(reread.preview.width, photo.preview.width)
        XCTAssertLessThan(
            StyleAdvisor.distance(
                try XCTUnwrap(LumaGrid(preview)),
                try XCTUnwrap(LumaGrid(reread.preview))), 0.02)
    }

    @MainActor
    func testRapidSelectionRejectsOldPreviewAndBoundsThumbnails() async throws {
        let photo = try fixture()
        let editor = PhotoEditor(photo: photo)
        let plans = ideas(sample())
        editor.choose(try XCTUnwrap(plans.first))
        let old = editor.request
        editor.choose(try XCTUnwrap(plans.last))
        editor.history.intensity(0.32)
        editor.accept(photo.preview, for: old)
        XCTAssertNil(editor.completed)
        await editor.render(editor.request)
        XCTAssertTrue(editor.ready)
        let thumb = try await editor.thumbnails.thumbnail(photo, recipe: editor.request.recipe)
        XCTAssertLessThanOrEqual(max(thumb.width, thumb.height), 168)
        editor.choose(nil)
        XCTAssertTrue(editor.current === photo.preview)
        editor.history.undo()
        XCTAssertEqual(editor.request.recipe.amount, 0.32)
    }

    func testCancelledStyleAssessmentStopsBeforeScoring() async throws {
        let photo = try fixture()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try StyleAdvisor.evaluate(photo.preview, intent: PhotoIntent()) { _ in
                XCTFail("Unexpected inference")
                return nil
            }
        }
        do { _ = try await task.value; XCTFail("Expected cancellation") } catch is CancellationError {}
    }
    #endif

    private var camera: CaptureHardware { CaptureHardware(bounds: -2...2, autoExposure: true) }

    func testModerateBacklightHasSmallerReversibleOption() {
        let box = CGRect(x: 0.25, y: 0.25, width: 0.35, height: 0.35)
        let face = CompositionScorer().measure(box, kind: .face, confidence: 0.93)
        let grid = LumaGrid { x, y in
            let inFace = (16...38).contains(x) && (16...38).contains(y)
            return (inFace ? 0.32 : 0.55) + ((x / 2 + y / 2).isMultiple(of: 2) ? 0.045 : -0.045)
        }
        let evidence = CaptureEvidence(grid: grid, subjects: [face], strong: false)
        guard case .offer(let offer) = CaptureAdvisor().assess(evidence, camera: camera) else { return XCTFail() }
        XCTAssertEqual(offer.adjustment, .bias(0.2))
        var manual = camera
        manual.bias = -0.2
        guard case .keep = CaptureAdvisor().assess(evidence, camera: manual) else { return XCTFail() }
    }

    func testBrightPatchNeedsConcentrationAndStableCamera() {
        let grid = LumaGrid { x, y in
            if (8..<18).contains(x) && (4..<14).contains(y) { return 1 }
            if y < 13 { return 0.86 }
            return x.isMultiple(of: 2) ? 0.39 : 0.43
        }
        let evidence = CaptureEvidence(grid: grid, subjects: [], strong: false)
        guard case .offer(let offer) = CaptureAdvisor().assess(evidence, camera: camera) else { return XCTFail() }
        XCTAssertEqual(offer.adjustment, .bias(-0.2))
        guard case .wait = CaptureAdvisor().assess(evidence, camera: camera, subjectMoving: true) else {
            return XCTFail()
        }
        var dim = camera
        dim.seconds = 0.08
        guard case .keep = CaptureAdvisor().assess(evidence, camera: dim) else { return XCTFail() }
    }

    func testOffPointFocusRequiresStrongLocalEvidenceAndNoTap() {
        let box = CGRect(x: 0.21, y: 0.4, width: 0.20, height: 0.20)
        let face = CompositionScorer().measure(box, kind: .face, confidence: 0.95)
        let input = sample()
        var m = input.metrics
        m.subjectBrightness = 0.46
        m.subjectEnergy = 0.045
        m.backgroundEdges = 0.16
        let evidence = CaptureEvidence(grid: input.grid, subjects: [face], strong: false, measured: m)
        var af = camera
        af.continuousFocusPoint = CGPoint(x: 0.5, y: 0.5)
        guard case .offer(let proposal) = CaptureAdvisor().assess(evidence, camera: af) else { return XCTFail() }
        XCTAssertEqual(proposal.adjustment, .focus(face.center))
        guard case .keep = CaptureAdvisor().assess(evidence, camera: af, userFocused: true) else { return XCTFail() }
    }

    func testSmallHorizonCorrectionNeedsMeasuredResidualAndNoGuide() throws {
        let input = sample()
        var m = input.metrics
        m.horizontalEdges = 0.81
        m.repetition = 0
        m.leftRight = 0
        m.topBottom = 0
        let assessment = PhotoAssessment(metrics: m, subjects: [], learned: nil, evidence: [])
        let tilt = EditEvidence(photo: assessment, grid: input.grid, horizon: Horizon(radians: 0.04, confidence: 0.94))
        let idea = try XCTUnwrap(EditAdvisor.proposals(tilt, intent: PhotoIntent()).first { $0.goal == .level })
        XCTAssertNil(EditAdvisor.value(idea, before: tilt, after: tilt))
        let corrected = EditEvidence(
            photo: assessment, grid: input.grid, horizon: Horizon(radians: 0.002, confidence: 0.91))
        XCTAssertNotNil(EditAdvisor.value(idea, before: tilt, after: corrected))
        XCTAssertFalse(EditAdvisor.proposals(tilt, intent: PhotoIntent(guided: true)).contains { $0.changesFrame })
    }
}
