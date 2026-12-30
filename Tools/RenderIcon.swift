// Run from the checkout with xcrun swift Tools/RenderIcon.swift.
// Edit Framer.svg once for the in-app mark and all home screen appearances.
import AppKit

let assets = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .appendingPathComponent("Framer/Assets.xcassets")
let source = try String(contentsOf: assets.appendingPathComponent("FramerMark.imageset/Framer.svg"), encoding: .utf8)
let size = 1024
let variants = [
    ("Framer", "#111313", "#C5F879"),
    ("Framer-Dark", "#060808", "#C5F879"),
    ("Framer-Tinted", "#000000", "#FFFFFF")
]

for (name, background, ink) in variants {
    let svg = source.replacingOccurrences(of: "#111313", with: background)
        .replacingOccurrences(of: "#C5F879", with: ink)
    guard let image = NSImage(data: Data(svg.utf8)),
          let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { fatalError("Cannot render \(name)") }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    image.draw(in: CGRect(x: 0, y: 0, width: size, height: size))
    NSGraphicsContext.restoreGraphicsState()
    guard let result = context.makeImage(),
          let png = NSBitmapImageRep(cgImage: result).representation(using: .png, properties: [:])
    else { fatalError("Cannot encode \(name)") }
    try png.write(to: assets.appendingPathComponent("AppIcon.appiconset/\(name).png"), options: .atomic)
}
