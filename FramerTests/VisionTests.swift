import XCTest
import CoreVideo
import ImageIO
import UniformTypeIdentifiers
@testable import Framer

#if DEBUG
final class VisionTests: XCTestCase {
    func testSampleSceneGoesThroughVision() throws {
        let scene = try TestImage(url: nil).observation
        XCTAssertEqual(scene.imageSize, CGSize(width: 900, height: 1200))
        XCTAssertTrue(scene.latencyMS.isFinite)
        XCTAssertGreaterThan(scene.latencyMS, 0)
        XCTAssertTrue(scene.failures.isEmpty, "Unavailable requests: \(scene.failures)")
    }

    func testPortraitPixelBufferWithCroppedViewfinder() throws {
        var storage: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 640, 480, kCVPixelFormatType_32BGRA, nil, &storage), kCVReturnSuccess)
        let buffer = try XCTUnwrap(storage)
        CVPixelBufferLockBaseAddress(buffer, [])
        memset(CVPixelBufferGetBaseAddress(buffer), 128, CVPixelBufferGetDataSize(buffer))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let scene = try VisionAnalyzer().analyze(buffer, viewport: CGSize(width: 390, height: 620))
        XCTAssertTrue(scene.subjects.isEmpty)
        XCTAssertEqual(scene.imageSize, CGSize(width: 480, height: 640))
        XCTAssertTrue(scene.failures.isEmpty, "Unavailable requests: \(scene.failures)")
    }

    func testEXIFAndReviewPreview() throws {
        let image = try TestScene.draw()
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: 6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let photo = try ReviewPhoto(data: data as Data)
        XCTAssertEqual(photo.original, data as Data)
        XCTAssertEqual(photo.preview.width, 1200)
        XCTAssertEqual(photo.preview.height, 900)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        try photo.original.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let sample = try TestImage(url: file)
        XCTAssertEqual(sample.observation.imageSize, CGSize(width: 1200, height: 900))
    }
}
#endif
