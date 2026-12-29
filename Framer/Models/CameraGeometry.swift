import Foundation
import ImageIO

enum PhotoAspect: String, CaseIterable, Codable, Sendable {
    case standard = "4:3", classic = "3:2", wide = "16:9", square = "1:1"

    func ratio(landscape: Bool) -> CGFloat {
        let value: CGFloat = switch self {
        case .standard: 4 / 3
        case .classic: 3 / 2
        case .wide: 16 / 9
        case .square: 1
        }
        return landscape ? value : 1 / value
    }
}

// Interface directions use the charging port as a reference. UIKit's device
// and interface enums have opposite names for the two landscape positions.
enum CameraOrientation: Sendable {
    case portrait, landscapeLeft, landscapeRight
    var landscape: Bool { self != .portrait }
}

struct SensorAngles: Sendable, Equatable {
    var portrait = 90
    var left = 180
    var right = 0

    func angle(_ orientation: CameraOrientation) -> Int {
        switch orientation {
        case .portrait: portrait
        case .landscapeLeft: left
        case .landscapeRight: right
        }
    }
}

struct CameraGeometry: Equatable, Sendable {
    var orientation = CameraOrientation.portrait
    var angles = SensorAngles()
    var mirrored = false
    var aspect = PhotoAspect.standard

    var ratio: CGFloat { aspect.ratio(landscape: orientation.landscape) }
    var degrees: Int { angles.angle(orientation) }

    // Mirror horizontally *after* rotation. Vision and CI both receive this
    // transform, so downstream boxes already refer to the image on screen.
    var exif: CGImagePropertyOrientation {
        switch degrees {
        case 90: mirrored ? .leftMirrored : .right
        case 180: mirrored ? .downMirrored : .down
        case 270: mirrored ? .rightMirrored : .left
        default: mirrored ? .upMirrored : .up
        }
    }

    func upright(_ size: CGSize) -> CGSize {
        degrees == 90 || degrees == 270 ? CGSize(width: size.height, height: size.width) : size
    }

    // Normalize only at the view boundary. The live preview layer
    // handles aspect fill, device coordinates and mirroring itself.
    static func normalized(_ point: CGPoint, in bounds: CGRect) -> CGPoint? {
        guard !bounds.isEmpty, bounds.contains(point) else { return nil }
        return CGPoint(x: (point.x - bounds.minX) / bounds.width, y: (point.y - bounds.minY) / bounds.height)
    }

    static func layerPoint(_ point: CGPoint, in bounds: CGRect) -> CGPoint? {
        guard !bounds.isEmpty, CGRect.frame.contains(point) else { return nil }
        return CGPoint(x: bounds.minX + point.x * bounds.width, y: bounds.minY + point.y * bounds.height)
    }

    // Same centered aspect fill as CoordinateConverter, rounded once at
    // each raster's resolution. The result has a top-left origin.
    static func frame(in size: CGSize, ratio: CGFloat?) -> CGRect {
        let full = CGRect(origin: .zero, size: size)
        guard let ratio, let mapping = CoordinateConverter(upright: size, viewport: CGSize(width: ratio, height: 1))
        else { return full }
        let box = mapping.visible.pixels(in: size)
        return CGRect(x: floor(box.minX + 0.00001), y: floor(box.minY + 0.00001),
                      width: max(1, box.width.rounded()), height: max(1, box.height.rounded()))
    }
}
