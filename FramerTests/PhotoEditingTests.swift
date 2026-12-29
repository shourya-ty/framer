import XCTest
import ImageIO
import CoreImage
import UniformTypeIdentifiers
@testable import Framer

final class PhotoEditingTests: XCTestCase {
    func testValidationAndHistoryCoalesceSliderEvents() {
        var edit = EditHistory()
        edit.beginDrag()
        edit.adjust(.exposure, to: -0.3)
        edit.adjust(.exposure, to: 5)
        edit.adjust(.exposure, to: .nan)
        edit.adjust(.contrast, to: .infinity)
        edit.endDrag()
        XCTAssertEqual(edit.current[.exposure], 1)
        XCTAssertEqual(edit.current[.contrast], 0)
        edit.undo()
        XCTAssertTrue(edit.current.isOriginal)
        XCTAssertFalse(edit.canUndo)
        edit.redo()
        XCTAssertEqual(edit.current[.exposure], 1)
        edit.reset()
        XCTAssertTrue(edit.current.isOriginal)
        edit.undo()
        edit.adjust(.saturation, to: -400)
        XCTAssertFalse(edit.canRedo)
        XCTAssertEqual(edit.current[.saturation], -100)
        XCTAssertEqual(Set(EditGroup.allCases.flatMap(\.controls)), Set(EditControl.allCases))
    }

    func testValidatedCropAndRotationGeometry() {
        var recipe = EditRecipe()
        recipe[.top] = 20
        recipe[.right] = 10
        let size = CGSize(width: 1000, height: 500)
        XCTAssertEqual(recipe.outputRect(in: size), CGRect(x: 0, y: 0, width: 900, height: 400))
        recipe[.top] = -50
        recipe[.right] = 0
        XCTAssertTrue(recipe.isOriginal)
        recipe[.straighten] = 100
        XCTAssertEqual(recipe[.straighten], 8)
        let rect = recipe.outputRect(in: size)
        XCTAssertLessThan(rect.width, 1000)
        XCTAssertEqual(rect.width / rect.height, 2, accuracy: 0.01)
        for edge in [EditControl.left, .top, .right, .bottom] { recipe[edge] = 80 }
        XCTAssertEqual(recipe.crop.area, 0.04, accuracy: 0.00001)
    }

    private func evidence(_ grid: LumaGrid, score: Double? = nil, subjects: [Placement] = []) -> EditEvidence {
        let m = grid.measure(.frame, subject: subjects.first?.box)
        let photo = PhotoAssessment(
            metrics: m, subjects: subjects, learned: score.map { AestheticSignal(overall: $0, utility: false) },
            evidence: [])
        return EditEvidence(photo: photo, grid: grid, subjects: subjects)
    }

    private var texture: LumaGrid {
        LumaGrid(rgb: { x, y in
            let v = 0.32 + Double((x / 4 + y / 4) % 4) * 0.085
            let offset = x < 32 ? 0.04 : -0.04
            return SIMD3(v + offset, v, v - offset)
        })
    }

    func testTonalEvidenceGeneratesAdaptiveRecipes() throws {
        let base = evidence(texture)
        let proposals = EditAdvisor.proposals(base, intent: PhotoIntent())
        let natural = try XCTUnwrap(proposals.first)
        XCTAssertEqual(natural.goal, .definition)
        XCTAssertGreaterThan(natural.recipe[.contrast], 0)
        XCTAssertEqual(natural.recipe[.warmth], 0)
        XCTAssertEqual(natural.recipe[.saturation], 0)
        XCTAssertEqual(proposals.last?.goal, .mono)
        XCTAssertEqual(proposals.last?.recipe[.saturation], -100)
        let changed = LumaGrid { x, y in 0.22 + Double((x / 4 + y / 4) % 4) * 0.112 }
        let other = try XCTUnwrap(EditAdvisor.proposals(evidence(changed), intent: PhotoIntent()).first)
        XCTAssertNotEqual(other.recipe[.contrast], natural.recipe[.contrast])
        XCTAssertNil(EditAdvisor.value(natural, before: base, after: evidence(texture, score: 0.96)))
    }

    func testStrongAndIntentionalPhotosHaveNoAutomaticEdit() {
        let strong = evidence(texture, score: 0.81)
        XCTAssertEqual(strong.photo.verdict, .strong)
        for item in [
            strong, evidence(LumaGrid { x, y in (x / 6 + y / 6) % 2 == 0 ? 0.03 : 0.24 }),
            evidence(LumaGrid { x, y in (x / 6 + y / 6) % 2 == 0 ? 0.01 : 0.96 }),
            evidence(LumaGrid { _, _ in 0.4 }),
        ] {
            XCTAssertTrue(EditAdvisor.proposals(item, intent: PhotoIntent()).isEmpty)
        }
    }

    func testGuidedIntentAndExposureAreRespected() {
        let base = evidence(texture)
        for intent in [
            PhotoIntent(guided: true, idea: .shadow), PhotoIntent(guided: true, idea: .accent),
            PhotoIntent(bias: -0.3), PhotoIntent(bias: 0.4),
        ] {
            XCTAssertTrue(EditAdvisor.proposals(base, intent: intent).isEmpty)
        }
        let protected = EditAdvisor.proposals(base, intent: PhotoIntent(guided: true, idea: .symmetry))
        XCTAssertFalse(protected.contains { $0.changesFrame || $0.goal == .mono })
    }

    func testBacklitFacePreservesColorAndSkipsSilhouette() throws {
        let box = CGRect(x: 0.3, y: 0.25, width: 0.4, height: 0.5)
        let face = CompositionScorer().measure(box, kind: .face, confidence: 1)
        func ideas(_ center: Double) -> [EditSuggestion] {
            let grid = LumaGrid { x, y in
                let face = (18...45).contains(x) && (15...48).contains(y)
                return (face ? center : 0.58) + ((x / 3 + y / 3) % 2 == 0 ? 0.05 : -0.05)
            }
            return EditAdvisor.proposals(evidence(grid, subjects: [face]), intent: PhotoIntent())
        }
        let proposal = try XCTUnwrap(ideas(0.26).first)
        XCTAssertEqual(proposal.goal, .portrait)
        XCTAssertGreaterThan(proposal.recipe[.shadows], 0)
        XCTAssertTrue(EditGroup.color.controls.allSatisfy { proposal.recipe[$0] == 0 })
        XCTAssertTrue(ideas(0.07).isEmpty)
    }

    func testRenderedClippingVetoesAModelGain() throws {
        let base = evidence(texture, score: 0.0)
        let proposal = try XCTUnwrap(EditAdvisor.proposals(base, intent: PhotoIntent()).first)
        let grid = texture
        let clipped = LumaGrid { x, y in x < 8 ? 1 : grid.values[y * 64 + x] }
        XCTAssertNil(EditAdvisor.value(proposal, before: base, after: evidence(clipped, score: 0.95)))
    }

    private func source(_ orientation: UInt32 = 1, type: UTType = .jpeg, p3: Bool = false) throws -> Data {
        let color = try XCTUnwrap(CGColorSpace(name: p3 ? CGColorSpace.displayP3 : CGColorSpace.sRGB))
        let ctx = try XCTUnwrap(
            CGContext(
                data: nil, width: 400, height: 240, bitsPerComponent: 8, bytesPerRow: 1600,
                space: color, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        for row in 0..<6 {
            for col in 0..<10 {
                let value = CGFloat((col + row) % 4) * 0.09
                ctx.setFillColor(
                    red: 0.3 + value, green: CGFloat(row) / 8 + 0.1, blue: CGFloat(col) / 14 + 0.1, alpha: 1)
                ctx.fill(CGRect(x: col * 40, y: row * 40, width: 40, height: 40))
            }
        }
        let image = try XCTUnwrap(ctx.makeImage())
        let bytes = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(bytes, type.identifier as CFString, 1, nil))
        let properties: [CFString: Any] = [
            kCGImagePropertyOrientation: orientation,
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifISOSpeedRatings: [320], kCGImagePropertyExifExposureTime: 0.01,
            ],
        ]
        CGImageDestinationAddImage(dest, image, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return bytes as Data
    }

    private func difference(_ first: CGImage, _ second: CGImage) throws -> Double {
        let a = try XCTUnwrap(LumaGrid(first)), b = try XCTUnwrap(LumaGrid(second))
        return zip(a.colors, b.colors).reduce(0.0) { sum, pair in
            let d = pair.0 - pair.1
            return sum + abs(d.x) + abs(d.y) + abs(d.z)
        } / Double(a.colors.count * 3)
    }

    func testAllEXIFOrientationsWithAsymmetricCropAndColor() throws {
        var recipe = EditRecipe()
        recipe[.left] = 10
        recipe[.bottom] = 25
        recipe[.contrast] = 12
        recipe[.warmth] = 9
        for raw: UInt32 in 1...8 {
            let input = try source(raw)
            let review = try ReviewPhoto(data: input)
            let edited = try PhotoRenderer.render(review.preview, recipe: recipe)
            let output = try PhotoExport.jpeg(original: input, recipe: recipe)
            let reread = try ReviewPhoto(data: output)
            XCTAssertEqual(reread.preview.width, raw > 4 ? 216 : 360)
            XCTAssertEqual(reread.preview.height, raw > 4 ? 300 : 180)
            XCTAssertEqual(reread.metadata.iso, 320)
            XCTAssertLessThan(try difference(reread.preview, edited), 0.015, "Orientation \(raw)")
            XCTAssertEqual(review.original, input)
        }
    }

    func testPreviewScaleAndFullResolutionExportAgree() throws {
        let photo = try ReviewPhoto(data: source(6, p3: true))
        var recipe = EditRecipe()
        recipe[.straighten] = 2.3
        recipe[.highlights] = -16
        recipe[.shadows] = 12
        recipe[.vibrance] = 15
        recipe[.right] = 10
        let base = try PhotoRenderer.resized(photo.preview, limit: 200)
        let preview = try PhotoRenderer.render(base, recipe: recipe)
        let result = try ReviewPhoto(data: PhotoExport.jpeg(original: photo.original, recipe: recipe))
        XCTAssertEqual(Double(result.preview.width), Double(preview.width) * 2, accuracy: 2)
        XCTAssertTrue(result.preview.colorSpace?.isWideGamutRGB == true)
        XCTAssertLessThan(try difference(preview, result.preview), 0.023)
        let original = try PhotoRenderer.render(photo.preview, recipe: EditRecipe())
        XCTAssertTrue(original === photo.preview)
    }

    func testLightAndColorControlsMoveInTheLabeledDirection() throws {
        let photo = try ReviewPhoto(data: source())
        func rgb(_ control: EditControl, _ value: Double) throws -> SIMD3<Double> {
            var recipe = EditRecipe()
            recipe[control] = value
            let grid = try XCTUnwrap(LumaGrid(PhotoRenderer.render(photo.preview, recipe: recipe)))
            return grid.colors.reduce(.zero, +) / Double(grid.colors.count)
        }
        let original = try rgb(.warmth, 0)
        let warm = try rgb(.warmth, 32)
        let tint = try rgb(.tint, 32)
        let grey = try rgb(.saturation, -100)
        XCTAssertGreaterThan(warm.x - warm.z, original.x - original.z)
        XCTAssertLessThan(tint.y - tint.x, original.y - original.x)
        XCTAssertLessThan(grey.max() - grey.min(), 0.01)
        XCTAssertGreaterThan(try rgb(.exposure, 0.3).y, original.y)
        XCTAssertLessThan(try rgb(.blackPoint, 24).y, original.y)
        XCTAssertLessThan(try rgb(.highlights, -24).y, original.y)
        XCTAssertGreaterThan(try rgb(.shadows, 24).y, original.y)
    }

    func testFullReviewBoundsModelRequestsAndMeasuresActualPreviews() throws {
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: 512, height: 512, bitsPerComponent: 8,
                bytesPerRow: 2048, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        for y in 0..<32 {
            for x in 0..<32 {
                let v = CGFloat((x * 7 + y * 5 + x * y) % 13) / 42 + 0.27
                context.setFillColor(red: v + 0.045, green: v, blue: v - 0.035, alpha: 1)
                context.fill(CGRect(x: x * 16, y: y * 16, width: 16, height: 16))
            }
        }
        let source = try XCTUnwrap(context.makeImage())
        var samples: [LumaGrid] = []
        let report = try EditAdvisor.evaluate(source, intent: PhotoIntent()) { image in
            if let grid = LumaGrid(image) { samples.append(grid) }
            return AestheticSignal(overall: -0.3, utility: false)
        }
        XCTAssertGreaterThan(report.evaluated, 0)
        XCTAssertLessThanOrEqual(report.evaluated, 3)
        XCTAssertEqual(samples.count, 1 + report.evaluated)
        XCTAssertNotEqual(samples.first?.values, samples.last?.values)
        XCTAssertEqual(report.suggestions.first?.goal, .definition)
        XCTAssertLessThanOrEqual(report.suggestions.count, 2)
        var calls = 0
        let fallback = try EditAdvisor.evaluate(source, intent: PhotoIntent()) { _ in
            calls += 1; return nil
        }
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(fallback.suggestions.first?.goal, .definition)
    }

    @MainActor
    func testPreviewNeedsAcceptanceAndUndoRestoresPreviousManualEdit() async throws {
        let editor = PhotoEditor(photo: try ReviewPhoto(data: source()))
        editor.history.adjust(.warmth, to: 6)
        let previous = editor.history.current
        let idea = try XCTUnwrap(EditAdvisor.proposals(evidence(texture), intent: PhotoIntent()).first)
        editor.trying = idea
        editor.apply()
        XCTAssertEqual(editor.history.current, previous)
        await editor.render(editor.request)
        XCTAssertTrue(editor.ready)
        XCTAssertEqual(editor.history.current, previous)
        editor.apply()
        XCTAssertEqual(editor.history.current, idea.recipe)
        editor.history.undo()
        XCTAssertEqual(editor.history.current, previous)
    }

    func testUnsupportedAndInvalidDataStillProtectOriginal() throws {
        let bytes = try source(type: .tiff)
        let photo = try ReviewPhoto(data: bytes)
        XCTAssertFalse(photo.editable)
        var recipe = EditRecipe()
        recipe[.contrast] = 20
        XCTAssertThrowsError(try PhotoExport.jpeg(original: bytes, recipe: recipe))
        XCTAssertThrowsError(try PhotoExport.jpeg(original: Data(), recipe: recipe))
        XCTAssertThrowsError(try ReviewPhoto(data: Data([0, 0, 1])))
        XCTAssertEqual(photo.original, bytes)
    }

    func testGainMapStaysWithTheOriginalOnly() throws {
        guard #available(iOS 18, *) else { throw XCTSkip("Adaptive HDR encoding requires iOS 18") }
        let base = try XCTUnwrap(CIImage(data: source(p3: true)))
        let hdr = base.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: 2.0])
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let data = try XCTUnwrap(CIContext().jpegRepresentation(of: base, colorSpace: space, options: [.hdrImage: hdr]))
        func hasMap(_ data: Data) throws -> Bool {
            let image = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
            return [kCGImageAuxiliaryDataTypeHDRGainMap, kCGImageAuxiliaryDataTypeISOGainMap].contains {
                CGImageSourceCopyAuxiliaryDataInfoAtIndex(image, 0, $0) != nil
            }
        }
        XCTAssertTrue(try hasMap(data))
        let review = try ReviewPhoto(data: data)
        var recipe = EditRecipe()
        recipe[.shadows] = 10
        let output = try PhotoExport.jpeg(original: review.original, recipe: recipe)
        XCTAssertFalse(try hasMap(output))
        XCTAssertEqual(review.original, data)
        let preview = try PhotoRenderer.render(review.preview, recipe: recipe)
        XCTAssertLessThan(try difference(preview, ReviewPhoto(data: output).preview), 0.016)
    }

    func testSeparateSaveResourcesAndNoRecompressionOfOriginal() throws {
        let input = try source()
        var recipe = EditRecipe()
        recipe[.exposure] = 0.15
        let copy = try PhotoExport.jpeg(original: input, recipe: recipe)
        XCTAssertNotEqual(input, copy)
        XCTAssertEqual(try SaveChoice.original.resources(original: input, edited: nil), [input])
        XCTAssertEqual(try SaveChoice.edited(recipe).resources(original: input, edited: copy), [copy])
        XCTAssertEqual(try SaveChoice.both(recipe).resources(original: input, edited: copy), [input, copy])
        XCTAssertThrowsError(try SaveChoice.both(recipe).resources(original: input, edited: nil))
        XCTAssertThrowsError(try PhotoExport.jpeg(original: input, recipe: EditRecipe()))
    }

    @MainActor
    func testPreviewResultsBelongToOnePhotoAndOneRecipe() throws {
        let first = try ReviewPhoto(data: source())
        let editor = PhotoEditor(photo: first)
        editor.history.adjust(.contrast, to: 20)
        let previous = editor.request
        let other = PhotoEditor(photo: try ReviewPhoto(data: first.original))
        other.history.adjust(.contrast, to: 20)
        other.accept(first.preview, for: previous)
        XCTAssertNil(other.rendered)
        editor.history.adjust(.exposure, to: 0.4)
        editor.accept(first.preview, for: previous)
        XCTAssertNil(editor.rendered)
        editor.accept(first.preview, for: editor.request)
        XCTAssertTrue(editor.ready)
        editor.history.reset()
        XCTAssertTrue(editor.current === first.preview)
    }

    @MainActor
    func testAbandonedReviewDoesNotPublishAnalysisOrPreview() async throws {
        let photo = try ReviewPhoto(data: source())
        let editor = PhotoEditor(photo: photo)
        editor.history.adjust(.shadows, to: 18)
        let task = Task {
            await editor.analyze()
            await editor.render(editor.request)
        }
        task.cancel()
        await task.value
        XCTAssertNil(editor.report)
        XCTAssertNil(editor.rendered)
        XCTAssertFalse(editor.analysisFailed)
        XCTAssertNil(editor.failure)
    }
}
