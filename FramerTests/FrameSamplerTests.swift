import XCTest
@testable import Framer

final class FrameSamplerTests: XCTestCase {
    func testDefaultSampling() {
        var sampler = FrameSampler()
        let ticks = (0..<60).filter { sampler.accepts(Double($0) / 60) }
        XCTAssertEqual(ticks, [0, 15, 30, 45])
    }

    func testCadenceAndDiscontinuity() {
        var sampler = FrameSampler(framesPerSecond: 2)
        XCTAssertFalse(sampler.accepts(.nan))
        XCTAssertTrue(sampler.accepts(5))
        XCTAssertFalse(sampler.accepts(5.49))
        XCTAssertTrue(sampler.accepts(5.5))
        XCTAssertTrue(sampler.accepts(50))
        XCTAssertFalse(sampler.accepts(50))
        XCTAssertTrue(sampler.accepts(0))
    }
}
