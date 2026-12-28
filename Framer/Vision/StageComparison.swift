#if DEBUG
import Foundation
import CoreGraphics

// Offline review only. The report carries rectangles and a small check for
// mismatched files. Previews always come from the currently opened test image.
struct StageComparison: Codable {
    struct Choice: Codable {
        let rect: CGRect
        let label: String
        let reason: String
    }

    let reference: [Double]
    let verdict: String
    let advice: String
    let choices: [Choice]

    init(image: CGImage, verdict: String, advice: String, choices: [Choice]) throws {
        reference = try Self.signature(image)
        self.verdict = verdict
        self.advice = advice
        self.choices = choices
    }

    private static func signature(_ image: CGImage) throws -> [Double] {
        guard
            let ctx = CGContext(
                data: nil, width: 12, height: 12, bitsPerComponent: 8, bytesPerRow: 12,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
        else { throw CocoaError(.fileReadUnknown) }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: 12, height: 12))
        guard let pixels = ctx.data?.assumingMemoryBound(to: UInt8.self) else { throw CocoaError(.fileReadUnknown) }
        return (0..<144).map { Double(pixels[$0]) }
    }

    static func read(_ url: URL, matching image: CGImage) throws -> Self {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 32768 else {
            throw CocoaError(.fileReadTooLarge)
        }
        let record = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        let observed = try signature(image)
        guard record.reference.count == observed.count,
            zip(record.reference, observed).reduce(0.0, { $0 + abs($1.0 - $1.1) }) < 144 * 3,
            record.choices.count <= 3,
            record.choices.allSatisfy({ CGRect.frame.contains($0.rect) && $0.rect.area >= 0.24 })
        else { throw CocoaError(.fileReadCorruptFile) }
        return record
    }
}
#endif
