import Foundation
import ImageIO

@main
enum Analyze {
    static func main() throws {
        let arguments = CommandLine.arguments.dropFirst()
        let compare = arguments.first == "--compare"
        let portrait = arguments.first == "--portrait-guide"
        let guide = portrait || arguments.first == "--guide"
        let pairs = guide || compare || arguments.first == "--pairs"
        let paths = arguments.dropFirst(compare ? 2 : pairs ? 1 : 0).map { URL(fileURLWithPath: $0) }
        let directory = URL(fileURLWithPath: ".build/comparisons").appendingPathComponent(UUID().uuidString)
        if pairs {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            print("Comparison sheets in", directory.path)
        }
        var index = 0
        for url in paths.isEmpty ? [nil] : paths.map(Optional.some) {
            try autoreleasepool {
                let sample = try TestImage(url: url)
                let scene: SceneObservation
                let source: CGImage
                if portrait {
                    let size = CGSize(width: sample.image.width, height: sample.image.height)
                    let scale = min(size.width / 3, size.height / 4).rounded(.down)
                    let view = CGRect(x: floor((size.width - scale * 3) / 2), y: floor((size.height - scale * 4) / 2),
                                      width: scale * 3, height: scale * 4)
                    guard let cropped = sample.image.cropping(to: view) else { throw CocoaError(.fileReadCorruptFile) }
                    source = cropped
                    scene = try VisionAnalyzer().analyze(cropped)
                } else {
                    source = sample.image
                    scene = sample.observation
                }
                let layout = CompositionAnalyzer().analyze(scene, viewport: scene.imageSize)
                let subjects = SubjectTracker.candidates(layout.subjects)
                print("\n", url?.lastPathComponent ?? "Sample scene")
                print(String(format: "Vision %.1f ms · %d visible subjects", scene.latencyMS, subjects.count))
                for subject in subjects { print(subject.kind.rawValue, subject.box) }
                if let horizon = layout.horizon {
                    print(String(format: "Horizon correction %+.1f° clockwise", horizon.clockwiseDegrees))
                }
                var simulation = GuideSimulation(source: source)
                let input = guide ? try simulation.view() : sample.image
                guard let result = CandidateSearch().discover(image: input, subjects: subjects,
                    source: scene.imageSize, explore: true, budget: 4, optics: guide ? .preview : nil, score: AestheticModel.score) else { return }
                print(String(format: "Assessment %.1f ms · %d model results · %d shortlisted",
                             result.elapsed * 1000, result.requests, result.evaluated))
                print(String(format: "Features %.2f ms · %d windows", result.trace.featureMS, result.trace.windows))
                print("Checked", result.trace.shortlist.joined(separator: ", "))
                print("Rejected", result.trace.rejected.joined(separator: ", "))
                report(result.original)
                if let tip = RecommendationEngine().coaching(result.original, stableAngle: layout.horizon?.clockwiseDegrees) {
                    print("Coach action", tip)
                }
                if guide {
                    index += 1
                    var images = [source]
                    if let item = result.choices.first {
                        print("Shot", item.intent, item.rect)
                        report(item.assessment)
                        let replay = try simulation.run(item)
                        print("Sequence", replay.path.joined(separator: " → "))
                        print("Match ms", replay.times.map { String(format: "%.2f", $0) }.joined(separator: " "))
                        print("End", replay.phase, replay.times.count, "observations", String(format: "%.3f", replay.overlap), "IoU")
                        images += [item.preview, replay.image]
                    } else { print("Scan") }
                    try sheet(images, to: directory.appendingPathComponent("\(index).jpg"))
                    return
                }
                for item in result.choices {
                    print(item.label, item.rect, String(format: "gain %+.3f", item.gain))
                    print(item.reason, String(format: "· retains %.0f%%", item.rect.area * 100))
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
                    var previous: [CGImage] = []
                    if compare {
                        let old = URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent("\(index).json")
                        let baseline = try StageComparison.read(old, matching: image)
                        try FileManager.default.copyItem(at: old, to: directory.appendingPathComponent("\(index).json"))
                        print("Stage 3", baseline.verdict, baseline.advice)
                        for item in baseline.choices {
                            print("Stage 3", item.label, item.reason, item.rect)
                            if let crop = image.cropping(to: item.rect.pixels(in: size).integral) { previous.append(crop) }
                        }
                        print("Sheet", index, "· original ·", previous.count, "old ·", result.choices.count, "new · tight")
                    }
                    try sheet([image] + previous + result.choices.map(\.preview) + [tight],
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
        print("Evidence / fit", value.observations.map {
            String(format: "%@ %.2f/%.2f", $0.technique.rawValue, $0.evidence, $0.fit)
        }.joined(separator: ", "))
        for feature in value.observations { print("Regions", feature.technique.rawValue, feature.regions) }
        let score = value.learned.map { String(format: "%.3f", $0.overall) + ($0.utility ? " utility" : "") } ?? "rules"
        let m = value.metrics
        print(value.verdict.rawValue, value.explanation, score,
              String(format: "contrast %.2f local %.2f balance %.2f symmetry %.2f pattern %.2f quiet %.2f",
                     m.contrast, m.localContrast, m.balance, m.symmetry, m.repetition, m.quietArea))
    }
}
