#if DEBUG
import XCTest
import UIKit
import CoreImage
import UniformTypeIdentifiers
@testable import Framer

final class CameraGeometryTests: XCTestCase {
    private let sensor = CGSize(width: 1200, height: 900)

    func testInterfaceDirectionIgnoresUnknownAndUnsupportedReadings() {
        XCTAssertNil(CameraOrientation(.unknown))
        XCTAssertNil(CameraOrientation(.portraitUpsideDown))
        XCTAssertEqual(CameraOrientation(.landscapeLeft), .landscapeLeft)
        XCTAssertEqual(CameraOrientation(.landscapeRight), .landscapeRight)
        XCTAssertEqual(CameraOrientation(.portrait), .portrait)
    }

    func testRearAndFrontRotationAndMirroring() {
        let front = SensorAngles(portrait: 90, left: 0, right: 180)
        let vertical = SensorAngles(portrait: 0, left: 270, right: 90)
        for (o, backTag, selfieTag, verticalTag) in [
            (CameraOrientation.portrait, CGImagePropertyOrientation.right,
             CGImagePropertyOrientation.leftMirrored, CGImagePropertyOrientation.upMirrored),
            (.landscapeLeft, .down, .upMirrored, .rightMirrored),
            (.landscapeRight, .up, .downMirrored, .leftMirrored)
        ] {
            let back = CameraGeometry(orientation: o)
            let selfie = CameraGeometry(orientation: o, angles: front, mirrored: true)
            let other = CameraGeometry(orientation: o, angles: vertical, mirrored: true)
            XCTAssertEqual(back.exif, backTag)
            XCTAssertEqual(selfie.exif, selfieTag)
            XCTAssertEqual(other.exif, verticalTag)
            XCTAssertEqual(back.upright(sensor), selfie.upright(sensor))
            XCTAssertEqual(other.upright(CGSize(width: 900, height: 1200)), back.upright(sensor))
        }
    }

    func testMirroringFlipsUprightPixelsExactlyOnce() throws {
        let image = try TestScene.draw()
        for direction in [CameraOrientation.portrait, .landscapeLeft, .landscapeRight] {
            var geometry = CameraGeometry(orientation: direction)
            let a = try XCTUnwrap(LumaGrid(PhotoRenderer.render(image, recipe: EditRecipe(), orientation: geometry.exif)))
            geometry.mirrored = true
            let b = try XCTUnwrap(LumaGrid(PhotoRenderer.render(image, recipe: EditRecipe(), orientation: geometry.exif)))
            var error = 0.0
            for i in a.values.indices { error += abs(a.values[i] - b.values[(i / 64) * 64 + 63 - i % 64]) }
            XCTAssertLessThan(error / Double(a.values.count), 0.005)
        }
    }

    func testFrameAndVisionBoxMatchAcrossAllRatiosAndDirections() throws {
        for o in [CameraOrientation.portrait, .landscapeLeft, .landscapeRight] {
            for aspect in PhotoAspect.allCases {
                let frame = CameraGeometry(orientation: o, aspect: aspect)
                let input = frame.upright(sensor)
                let crop = CameraGeometry.frame(in: input, ratio: frame.ratio)
                XCTAssertEqual(crop.width / crop.height, frame.ratio, accuracy: 0.002)
                XCTAssertEqual(crop.midX, input.width / 2, accuracy: 1)
                XCTAssertEqual(crop.midY, input.height / 2, accuracy: 1)
                let mapping = try XCTUnwrap(CoordinateConverter(upright: input, viewport: crop.size))
                let region = mapping.visible
                let box = CGRect(x: region.minX + region.width * 0.15, y: region.minY + region.height * 0.6,
                                 width: region.width * 0.25, height: region.height * 0.3)
                let scene = SceneObservation(imageSize: input, subjects: [
                    SubjectObservation(kind: .face, confidence: 1, visionBox: box)
                ], horizon: nil, latencyMS: 0, failures: [])
                let subject = try XCTUnwrap(CompositionAnalyzer().analyze(scene, viewport: crop.size).primary)
                XCTAssertEqual(subject.box.minX, 0.15, accuracy: 1e-6)
                XCTAssertEqual(subject.box.minY, 0.1, accuracy: 1e-6)
                XCTAssertEqual(subject.box.maxY, 0.4, accuracy: 1e-6)
            }
        }
    }

    func testFocusConversionAtPreviewBoundary() throws {
        for size in [sensor, CGSize(width: 300, height: 400), CGSize(width: 360, height: 360)] {
            let bounds = CGRect(origin: CGPoint(x: 10, y: 5), size: size)
            let focus = CGPoint(x: 0.25, y: 0.75)
            let layer = try XCTUnwrap(CameraGeometry.layerPoint(focus, in: bounds))
            XCTAssertEqual(CameraGeometry.normalized(layer, in: bounds), focus)
            XCTAssertEqual(layer.x, 10 + size.width / 4)
            XCTAssertNil(CameraGeometry.normalized(.zero, in: bounds))
            XCTAssertNil(CameraGeometry.layerPoint(CGPoint(x: -0.1, y: 0), in: bounds))
        }
        XCTAssertNil(CameraGeometry.layerPoint(.zero, in: .zero))
    }

    func testLandscapeVisionReceivesSensorDimensions() throws {
        var storage: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 640, 480, kCVPixelFormatType_32BGRA, nil, &storage), kCVReturnSuccess)
        let pixels = try XCTUnwrap(storage)
        CVPixelBufferLockBaseAddress(pixels, [])
        memset(CVPixelBufferGetBaseAddress(pixels), 128, CVPixelBufferGetDataSize(pixels))
        CVPixelBufferUnlockBaseAddress(pixels, [])
        for orientation in [CameraOrientation.landscapeLeft, .landscapeRight] {
            let frame = CameraGeometry(orientation: orientation, mirrored: true, aspect: .wide)
            let scene = try VisionAnalyzer().analyze(pixels, viewport: CGSize(width: 320, height: 180), geometry: frame)
            XCTAssertEqual(scene.imageSize, CGSize(width: 640, height: 480))
            XCTAssertTrue(scene.failures.isEmpty)
        }
    }

    func testMovementOutsideSelectedFrameDoesNotInvalidateScene() throws {
        var storage: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 128, 96, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                                           nil, &storage), kCVReturnSuccess)
        let buffer = try XCTUnwrap(storage)
        let crop = CGRect(x: 0.25, y: 0, width: 0.5, height: 1)
        func paint(_ border: Int32) {
            CVPixelBufferLockBaseAddress(buffer, [])
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            let bytes = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!
            for row in 0..<96 {
                let start = bytes.advanced(by: row * CVPixelBufferGetBytesPerRowOfPlane(buffer, 0))
                memset(start, border, 128)
                memset(start.advanced(by: 32), 120, 64)
            }
        }
        paint(0)
        let before = try XCTUnwrap(SceneSignature(buffer, crop: crop))
        let full = try XCTUnwrap(SceneSignature(buffer))
        paint(255)
        XCTAssertTrue(try XCTUnwrap(SceneSignature(buffer)).differs(from: full, motion: true))
        XCTAssertFalse(try XCTUnwrap(SceneSignature(buffer, crop: crop)).differs(from: before, motion: true))
    }

    func testTurnWithSameViewportRejectsOldResult() {
        var gate = AnalysisSettings()
        gate.invalidate(viewport: sensor, enabled: true, geometry: CameraGeometry(orientation: .landscapeLeft))
        let old = AnalysisResult(generation: gate.generation, observation: nil, frequency: nil, completed: 1)
        gate.invalidate(viewport: sensor, enabled: true, geometry: CameraGeometry(orientation: .landscapeRight))
        XCTAssertFalse(gate.accepts(old, now: 1.1))
        XCTAssertEqual(gate.geometry.exif, .up)
    }

    @MainActor func testLevelRejectsAmbiguousReadingsAndFollowsInterface() {
        XCTAssertEqual(CameraLevel.roll(x: 0, y: -1, z: 0, orientation: .portrait), 0)
        XCTAssertEqual(CameraLevel.roll(x: 1, y: 0, z: 0, orientation: .landscapeLeft), 0)
        XCTAssertEqual(CameraLevel.roll(x: -1, y: 0, z: 0, orientation: .landscapeRight), 0)
        XCTAssertNil(CameraLevel.roll(x: 0, y: 0, z: 1, orientation: .landscapeLeft))
        XCTAssertNil(CameraLevel.roll(x: 0.5, y: -1.8, z: 0, orientation: .portrait))
    }

    func testGuideUsesVisibleLandscapeAndSquarePixels() throws {
        let image = try PhotoRenderer.render(TestScene.draw(), recipe: EditRecipe(), orientation: .right)
        let face = CompositionScorer().measure(CGRect(x: 0.31, y: 0.27, width: 0.18, height: 0.2),
                                               kind: .face, confidence: 1)
        for aspect in PhotoAspect.allCases {
            let crop = CameraGeometry.frame(in: sensor, ratio: aspect.ratio(landscape: true))
            let view = try XCTUnwrap(image.cropping(to: crop))
            let result = try XCTUnwrap(CandidateSearch().discover(image: view, subjects: [face],
                source: crop.size, explore: true, budget: 4, optics: .preview) { _ in nil })
            XCTAssertFalse(result.choices.isEmpty)
            for item in result.choices {
                XCTAssertEqual(item.rect.width, item.rect.height, accuracy: 0.001)
                XCTAssertEqual(Double(item.preview.width) / Double(item.preview.height),
                               aspect.ratio(landscape: true), accuracy: 0.008)
            }
        }
        XCTAssertEqual(FramingTarget.instruction(for: CGRect(x: 0.3, y: 0.2, width: 0.6, height: 0.6)), .right)
        XCTAssertEqual(FramingTarget.instruction(for: CGRect(x: 0.2, y: 0.1, width: 0.6, height: 0.6)), .up)
    }

    func testFramedExportStartsFromUprightSourceAndPreservesBytes() throws {
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try TestScene.draw(), [kCGImagePropertyOrientation: 6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let geometry = CameraGeometry(orientation: .landscapeRight, aspect: .wide)
        let photo = try ReviewPhoto(data: data as Data, geometry: geometry)
        XCTAssertEqual(photo.fullPreview.height, 900)
        XCTAssertEqual(photo.preview.height, 675)
        XCTAssertTrue(photo.framed)
        var recipe = EditRecipe()
        for amount in [0.0, 20.0] {
            recipe[.top] = amount
            let bytes = try PhotoExport.jpeg(original: photo.original, recipe: recipe, frameRatio: geometry.ratio)
            let exported = try ReviewPhoto(data: bytes)
            XCTAssertEqual(exported.preview.height, amount == 0 ? 675 : 540)
            let preview = try PhotoRenderer.render(photo.preview, recipe: recipe)
            let distance = StyleAdvisor.distance(try XCTUnwrap(LumaGrid(preview)), try XCTUnwrap(LumaGrid(exported.preview)))
            XCTAssertLessThan(distance, 0.014)
        }
        XCTAssertEqual(photo.original, data as Data)
    }
}
#endif
