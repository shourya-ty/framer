import Foundation
import ImageIO

@main
enum Analyze {
    static func main() throws {
        let arguments = CommandLine.arguments.dropFirst()
        let pairs = arguments.first == "--pairs"
        let paths = arguments.dropFirst(pairs ? 1 : 0).map { URL(fileURLWithPath: $0) }
        let directory = URL(fileURLWithPath: ".build/comparisons").appendingPathComponent(UUID().uuidString)
        if pairs {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            print("Comparison sheets in", directory.path)
        }
        var index = 0
        for url in paths.isEmpty ? [nil] : paths.map(Optional.some) {
            try autoreleasepool {
                let sample = try TestImage(url: url)
                let scene = sample.observation
                let layout = CompositionAnalyzer().analyze(scene, viewport: scene.imageSize)
                let subjects = SubjectTracker.candidates(layout.subjects)
                print("\n", url?.lastPathComponent ?? "Sample scene")
                print(String(format: "Vision %.1f ms · %d visible subjects", scene.latencyMS, subjects.count))
                for subject in subjects { print(subject.kind.rawValue, subject.box) }
                if let horizon = layout.horizon {
                    print(String(format: "Horizon correction %+.1f° clockwise", horizon.clockwiseDegrees))
                }
                guard let result = CandidateSearch().discover(image: sample.image, subjects: subjects,
                    source: scene.imageSize, explore: true, budget: 4, score: AestheticModel.score) else { return }
                print(String(format: "Assessment %.1f ms · %d model results · %d shortlisted",
                             result.elapsed * 1000, result.requests, result.evaluated))
                report(result.original)
                for item in result.choices {
                    print(item.technique.rawValue, item.rect, String(format: "gain %+.3f", item.gain))
                    report(item.assessment)
                }
                if pairs {
                    index += 1
                    let image = sample.image
                    let size = CGSize(width: image.width, height: image.height)
                    guard let tight = image.cropping(to: CGRect(x: 0.33, y: 0.33, width: 0.34, height: 0.34).pixels(in: size).integral)
                    else { return }
                    let tightScene = try VisionAnalyzer().analyze(tight)
                    let tightLayout = CompositionAnalyzer().analyze(tightScene, viewport: tightScene.imageSize)
                    if let control = CandidateSearch().discover(image: tight,
                        subjects: SubjectTracker.candidates(tightLayout.subjects), source: tightScene.imageSize,
                        explore: false, budget: 0, score: AestheticModel.score) {
                        print("Tight control")
                        report(control.original)
                    }
                    try sheet([image] + result.choices.map(\.preview) + [tight],
                              to: directory.appendingPathComponent("\(index).jpg"))
                }
                if !scene.failures.isEmpty { print("Unavailable requests", scene.failures) }
            }
        }
    }

    static func sheet(_ images: [CGImage], to url: URL) throws {
        let width = 300 * images.count
        guard let ctx = CGContext(data: nil, width: width, height: 300, bitsPerComponent: 8,
                                  bytesPerRow: 4 * width, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw CocoaError(.fileWriteUnknown) }
        ctx.interpolationQuality = .high
        for (i, image) in images.enumerated() {
            let scale = 290 / Double(max(image.width, image.height))
            let w = Double(image.width) * scale, h = Double(image.height) * scale
            ctx.draw(image, in: CGRect(x: Double(i * 300 + 150) - w / 2, y: 150 - h / 2, width: w, height: h))
        }
        guard let result = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(dest, result, nil)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    }

    static func report(_ value: PhotoAssessment) {
        let score = value.learned.map { String(format: "%.3f", $0.overall) + ($0.utility ? " utility" : "") } ?? "rules"
        let m = value.metrics
        print(value.verdict.rawValue, value.explanation, score,
              String(format: "contrast %.2f local %.2f balance %.2f symmetry %.2f pattern %.2f quiet %.2f",
                     m.contrast, m.localContrast, m.balance, m.symmetry, m.repetition, m.quietArea))
    }
}
