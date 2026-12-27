#if DEBUG
import CoreGraphics
import Foundation

// A fixed, synthetic scene for simulator smoke tests. No detections are baked in.
enum TestScene {
    static func draw() throws -> CGImage {
        let rgb = CGColorSpaceCreateDeviceRGB()
        guard let c = CGContext(data: nil, width: 900, height: 1200, bitsPerComponent: 8,
                                bytesPerRow: 3600, space: rgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw CocoaError(.fileReadUnknown) }

        func color(_ hex: Int) -> CGColor {
            CGColor(red: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255,
                    blue: CGFloat(hex & 255) / 255, alpha: 1)
        }
        func polygon(_ fill: Int, _ vertices: [(Int, Int)]) {
            c.setFillColor(color(fill))
            c.addLines(between: vertices.map { CGPoint(x: $0.0, y: $0.1) })
            c.fillPath()
        }
        func gradient(_ colors: [Int], from: Int, to: Int) {
            guard let stops = CGGradient(colorsSpace: rgb, colors: colors.map(color) as CFArray, locations: nil) else { return }
            c.drawLinearGradient(stops, start: CGPoint(x: 0, y: from), end: CGPoint(x: 0, y: to), options: [])
        }

        // Deliberate roll to exercise real horizon estimation.
        c.translateBy(x: 450, y: 600)
        c.rotate(by: -0.08)
        c.scaleBy(x: 1.12, y: 1.12)
        c.translateBy(x: -450, y: -600)
        gradient([0x496886, 0xe8977e, 0xffdb92], from: 1200, to: 465)
        c.setFillColor(color(0xffebaf))
        c.fillEllipse(in: CGRect(x: 185, y: 608, width: 162, height: 162))
        polygon(0xaa7580, [(0, 540), (90, 585), (172, 536), (450, 490), (622, 520),
                           (775, 595), (900, 630), (900, 450), (0, 450)])
        polygon(0x575675, [(0, 556), (102, 520), (298, 484), (460, 473), (635, 486),
                           (835, 536), (900, 562), (900, 449), (0, 449)])
        gradient([0xe89d80, 0x52677e, 0x142c45], from: 465, to: 0)
        for i in 0..<360 {
            c.setFillColor(color(i % 3 == 0 ? 0xffdc9d : 0x423952).copy(alpha: 0.25)!)
            c.fill(CGRect(x: (i * 157) % 940 - 40, y: (i * 41) % 465, width: 14 + i % 72, height: 2))
        }
        polygon(0x1a243b, [(484, 318), (742, 324), (704, 286), (510, 286)])
        polygon(0x283448, [(612, 313), (612, 618), (618, 616), (618, 313)])
        polygon(0xfff4d6, [(602, 606), (602, 344), (490, 351)])
        polygon(0xe55c3c, [(628, 574), (734, 354), (628, 344)])
        guard let image = c.makeImage() else { throw CocoaError(.fileReadUnknown) }
        return image
    }
}
#endif
