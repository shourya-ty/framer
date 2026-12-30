import CoreImage
import ImageIO
import UniformTypeIdentifiers

enum EditError: LocalizedError {
    case unsupported, render, encode
    var errorDescription: String? {
        switch self {
        case .unsupported: "This file can only be saved in its original format."
        case .render: "Framer couldn’t render the edit. The original is still available."
        case .encode: "The edited copy could not be exported. The original is still available."
        }
    }
}

enum PhotoRenderer {
    // CIContext manages its own thread-safe render resources. Each graph and
    // its filters are local to a single request.
    private static let context = CIContext(options: [.cacheIntermediates: false])
    static func clearCaches() { context.clearCaches() }
    static let exportNote =
        "The edit is an SDR JPEG with selected camera details. Save Edited discards the unsaved original. Choose Save Both to keep the original format, HDR and full metadata too."

    static func supports(_ source: CGImageSource) -> Bool {
        guard let type = CGImageSourceGetType(source) as String? else { return false }
        return [UTType.jpeg, .heic, .heif, .png].contains { $0.identifier == type }
    }

    static func thumbnail(_ source: CGImageSource, limit: Int) throws -> CGImage {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceDecodeRequest: kCGImageSourceDecodeToSDR,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: limit,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { throw EditError.unsupported }
        return image
    }

    static func resized(_ image: CGImage, limit: Int) throws -> CGImage {
        let scale = Double(limit) / Double(max(image.width, image.height))
        guard scale < 1 else { return image }
        let size = CGSize(
            width: (Double(image.width) * scale).rounded(), height: (Double(image.height) * scale).rounded())
        let scaled = CIImage(cgImage: image).applyingFilter(
            "CILanczosScaleTransform",
            parameters: [kCIInputScaleKey: scale])
        return try raster(scaled.cropped(to: CGRect(origin: .zero, size: size)), source: image)
    }

    private static func raster(_ image: CIImage, source: CGImage) throws -> CGImage {
        let profile = source.colorSpace?.isWideGamutRGB == true ? CGColorSpace.displayP3 : CGColorSpace.sRGB
        guard let space = CGColorSpace(name: profile),
            let result = context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: space)
        else { throw EditError.render }
        return result
    }

    static func render(
        _ source: CGImage, recipe: EditRecipe,
        orientation: CGImagePropertyOrientation = .up, frameRatio: CGFloat? = nil
    ) throws -> CGImage {
        try Task.checkCancellation()
        if recipe.isOriginal && orientation == .up && frameRatio == nil { return source }
        var image = CIImage(cgImage: source).oriented(orientation)
        if let frameRatio {
            var rect = CameraGeometry.frame(in: image.extent.size, ratio: frameRatio)
            rect.origin.y = image.extent.height - rect.maxY
            image = image.cropped(to: rect).transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
        }
        let size = image.extent.size
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        if recipe.radians != 0 {
            let turn = CGAffineTransform(translationX: center.x, y: center.y)
                .rotated(by: recipe.radians).translatedBy(x: -center.x, y: -center.y)
            image = image.clampedToExtent().transformed(by: turn)
        }
        let rect = recipe.outputRect(in: size)
        image = image.cropped(to: rect).transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))

        if recipe[.exposure] != 0 {
            image = image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: recipe[.exposure]])
        }
        if recipe[.warmth] != 0 || recipe[.tint] != 0 {
            image = image.applyingFilter(
                "CITemperatureAndTint",
                parameters: [
                    "inputNeutral": CIVector(x: 6500, y: 0),
                    "inputTargetNeutral": CIVector(x: 6500 - 32 * recipe[.warmth], y: -recipe[.tint]),
                ])
        }

        // Small independent moves in the perceptual tone curve. Leave the
        // endpoints anchored unless the photographer explicitly moves black.
        let contrast = recipe[.contrast] / 1000
        let shadow = recipe[.shadows] / 500
        let highlight = recipe[.highlights] / 500
        let black = recipe[.blackPoint] / 1000
        if contrast != 0 || shadow != 0 || highlight != 0 || black != 0 {
            image = image.applyingFilter(
                "CIToneCurve",
                parameters: [
                    "inputPoint0": CIVector(x: max(0, black), y: max(0, -black)),
                    "inputPoint1": CIVector(x: 0.25, y: 0.25 + shadow - contrast - black / 2),
                    "inputPoint2": CIVector(x: 0.5, y: 0.5 + (shadow + highlight) / 4),
                    "inputPoint3": CIVector(x: 0.75, y: 0.75 + highlight + contrast),
                    "inputPoint4": CIVector(x: 1, y: 1),
                ])
        }
        if recipe[.vibrance] != 0 {
            image = image.applyingFilter("CIVibrance", parameters: ["inputAmount": recipe[.vibrance] / 100])
        }
        if recipe[.saturation] != 0 {
            image = image.applyingFilter(
                "CIColorControls", parameters: [kCIInputSaturationKey: 1 + recipe[.saturation] / 100])
        }
        return try raster(image, source: source)
    }
}

enum PhotoExport {
    // Never attach the source's orientation, thumbnail, maker notes, gain
    // map, or stale dimensions to pixels that have already been transformed.
    private static func properties(_ tags: [CFString: Any], result: CGImage) -> CFDictionary {
        let keys = [
            kCGImagePropertyExifDateTimeOriginal, kCGImagePropertyExifDateTimeDigitized,
            kCGImagePropertyExifOffsetTimeOriginal, kCGImagePropertyExifFNumber, kCGImagePropertyExifExposureTime,
            kCGImagePropertyExifExposureBiasValue, kCGImagePropertyExifISOSpeedRatings,
            kCGImagePropertyExifFocalLength, kCGImagePropertyExifFocalLenIn35mmFilm,
            kCGImagePropertyExifLensModel, kCGImagePropertyExifFlash, kCGImagePropertyExifWhiteBalance,
        ]
        var exif = (tags[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]).filter { keys.contains($0.key) }
        exif[kCGImagePropertyExifPixelXDimension] = result.width
        exif[kCGImagePropertyExifPixelYDimension] = result.height
        let tiff = (tags[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]).filter {
            [kCGImagePropertyTIFFMake, kCGImagePropertyTIFFModel, kCGImagePropertyTIFFDateTime].contains($0.key)
        }
        let options: [CFString: Any] = [
            kCGImagePropertyExifDictionary: exif, kCGImagePropertyTIFFDictionary: tiff,
            kCGImagePropertyOrientation: 1, kCGImageDestinationLossyCompressionQuality: 0.96,
        ]
        return options as CFDictionary
    }

    static func jpeg(original: Data, recipe: EditRecipe, frameRatio: CGFloat? = nil) throws -> Data {
        try Task.checkCancellation()
        guard !recipe.isOriginal || frameRatio != nil,
            let source = CGImageSourceCreateWithData(original as CFData, nil), PhotoRenderer.supports(source),
            let tags = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { throw EditError.unsupported }
        let options: [CFString: Any] = [
            kCGImageSourceShouldCache: false, kCGImageSourceDecodeRequest: kCGImageSourceDecodeToSDR,
        ]
        guard let full = CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
        else { throw EditError.unsupported }
        let raw = (tags[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
        let result = try PhotoRenderer.render(
            full, recipe: recipe,
            orientation: CGImagePropertyOrientation(rawValue: raw) ?? .up, frameRatio: frameRatio)
        try Task.checkCancellation()
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw EditError.encode }
        CGImageDestinationAddImage(destination, result, properties(tags, result: result))
        guard CGImageDestinationFinalize(destination) else { throw EditError.encode }
        return data as Data
    }
}
