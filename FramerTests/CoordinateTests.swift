import XCTest
@testable import Framer

final class CoordinateTests: XCTestCase {
    private let square = CGSize(width: 300, height: 300)

    func testBottomLeftToTopLeftAndMirroring() throws {
        let box = CGRect(x: 0.12, y: 0.65, width: 0.2, height: 0.25)
        for mirror in [true, false] {
            let converter = try XCTUnwrap(CoordinateConverter(upright: square, viewport: square, mirrored: mirror))
            let result = try XCTUnwrap(converter.map(box))
            XCTAssertEqual(result.minY, 0.1, accuracy: 1e-9)
            XCTAssertEqual(result.minX, mirror ? 0.68 : 0.12, accuracy: 1e-9)
        }
    }

    func testWideImageSideCrop() throws {
        let converter = try XCTUnwrap(CoordinateConverter(upright: CGSize(width: 600, height: 300), viewport: square))
        XCTAssertEqual(converter.visible, CGRect(x: 0.25, y: 0, width: 0.5, height: 1))
        XCTAssertNil(converter.map(CGRect(x: 0, y: 0, width: 0.25, height: 1)))
        let result = try XCTUnwrap(converter.map(CGRect(x: 0.125, y: 0.25, width: 0.25, height: 0.25)))
        XCTAssertEqual(result, CGRect(x: 0, y: 0.5, width: 0.25, height: 0.25))
    }

    func testTallImageVerticalCrop() throws {
        let converter = try XCTUnwrap(CoordinateConverter(upright: CGSize(width: 300, height: 600), viewport: square))
        XCTAssertEqual(converter.visible, CGRect(x: 0, y: 0.25, width: 1, height: 0.5))
        let result = try XCTUnwrap(converter.map(CGRect(x: 0, y: 0.5, width: 1, height: 0.375)))
        XCTAssertEqual(result, CGRect(x: 0, y: 0, width: 1, height: 0.5))
        XCTAssertNil(CoordinateConverter(upright: .zero, viewport: square))
        XCTAssertNil(converter.map(.null))
    }
}
