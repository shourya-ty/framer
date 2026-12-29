import Foundation
import ImageIO

struct StillMetadata: Sendable {
    let iso: Double?
    let seconds: Double?
    let bias: Double?
    let focalLength: Double?
    let whiteBalance: Int?
    let flash: Int?
    let dimensions: CGSize

    init(source: CGImageSource) {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let exif = properties?[kCGImagePropertyExifDictionary] as? [CFString: Any]
        iso = (exif?[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber])?.first?.doubleValue
        seconds = (exif?[kCGImagePropertyExifExposureTime] as? NSNumber)?.doubleValue
        bias = (exif?[kCGImagePropertyExifExposureBiasValue] as? NSNumber)?.doubleValue
        focalLength = (exif?[kCGImagePropertyExifFocalLength] as? NSNumber)?.doubleValue
        whiteBalance = (exif?[kCGImagePropertyExifWhiteBalance] as? NSNumber)?.intValue
        flash = (exif?[kCGImagePropertyExifFlash] as? NSNumber)?.intValue
        dimensions = CGSize(
            width: (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0,
            height: (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0)
    }

    var summary: String {
        var fields = ["\(Int(dimensions.width)) × \(Int(dimensions.height))"]
        if let iso { fields.append(String(format: "ISO %.0f", iso)) }
        if let seconds { fields.append(String(format: "%.2f ms", seconds * 1000)) }
        if let bias { fields.append(String(format: "%+.2f EV", bias)) }
        if let focalLength { fields.append(String(format: "%.1f mm", focalLength)) }
        if let whiteBalance { fields.append(whiteBalance == 0 ? "Auto WB" : "Manual WB") }
        if let flash { fields.append(flash & 1 == 1 ? "Flash fired" : "No flash fired") }
        return fields.joined(separator: " · ")
    }

    func biasReport(comparedWith requested: Float) -> String {
        guard let bias else { return "The file has no exposure bias tag." }
        return abs(bias - Double(requested)) < 0.06
            ? "The reported bias matches the camera reading."
            : "The reported bias differs from the camera reading."
    }
}
