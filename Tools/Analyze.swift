import Foundation
import ImageIO
import CoreText

@main
enum Analyze {
    static func main() throws {
        let arguments = CommandLine.arguments.dropFirst()
        if let mode = arguments.first, ["--personalize", "--profile-cost", "--baseline-cost"].contains(mode) {
            try study(arguments.dropFirst().map { URL(fileURLWithPath: $0) }, mode: mode)
            return
        }
        if arguments.first == "--compare-edits", let log = arguments.dropFirst().first {
            let lines = try String(contentsOfFile: log, encoding: .utf8).components(separatedBy: .newlines)
            guard let first = lines.first, first.hasPrefix("Comparison sheets in ") else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try review(arguments.dropFirst(2).map { URL(fileURLWithPath: $0) }, previous: lines)
            return
        }
        if arguments.first == "--edits" {
            try review(arguments.dropFirst().map { URL(fileURLWithPath: $0) })
            return
        }
        let pairedCaptures = arguments.first == "--capture-pair"
        let capture = pairedCaptures || arguments.first == "--capture"
        let compare = arguments.first == "--compare"
        let portrait = arguments.first == "--portrait-guide"
        let guide = portrait || arguments.first == "--guide"
        let pairs = guide || compare || arguments.first == "--pairs"
        let paths = arguments.dropFirst(compare ? 2 : (pairs || capture) ? 1 : 0).map { URL(fileURLWithPath: $0) }
        let directory = URL(fileURLWithPath: ".build/comparisons").appendingPathComponent(UUID().uuidString)
        if pairedCaptures && paths.count != 2 {
            print("Usage: Tools/analyze --capture-pair auto.jpg adjusted.jpg")
            throw CocoaError(.fileReadInvalidFileName)
        }
        var originals: [CGImage] = []
        if pairs || pairedCaptures {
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
                if capture {
                    if pairedCaptures {
                        originals.append(source)
                        print(originals.count == 1 ? "Automatic" : "Adjusted")
                    }
                    try captureReport(image: simulation.view(), url: url, subjects: subjects, size: scene.imageSize)
                    return
                }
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
        if pairedCaptures {
            try sheet(originals, to: directory.appendingPathComponent("pair.jpg"), cell: 900)
            print("Left is automatic. Right is adjusted. Compare framing before judging the change.")
        }
    }

    // A single still can exercise the evidence rules, never temporal confirmation
    // or hardware success. Pass real auto/adjusted files in order for comparison.
    static func captureReport(image: CGImage, url: URL?, subjects: [Placement], size: CGSize) throws {
        if let url, let raw = CGImageSourceCreateWithURL(url as CFURL, nil) {
            print("Original metadata", StillMetadata(source: raw).summary)
        }
        guard let grid = LumaGrid(image),
              let result = CandidateSearch().discover(image: image, subjects: subjects, source: size,
                  explore: false, budget: 0, inputGrid: grid, score: AestheticModel.score) else { return }
        let example = CaptureHardware(bounds: -2...2, autoExposure: true, continuousFocusPoint: .init(x: 0.5, y: 0.5))
        let start = ProcessInfo.processInfo.systemUptime
        let evidence = CaptureEvidence(grid: grid, subjects: subjects, strong: result.original.verdict == .strong)
        let decision = CaptureAdvisor().assess(evidence, camera: example)
        let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
        let m = evidence.metrics
        print(String(format: "Capture %.3f ms · highlights %.3f shadows %.3f detail %.3f warmth %.3f",
                     elapsed, m.highlights, m.shadows, m.fineDetail, evidence.warmth))
        print(String(format: "Upper white %.3f bright tones %.3f lower %.3f · mean %.3f",
                     evidence.brightTop, evidence.upperDetail, evidence.lowerTone, m.brightness))
        if let tone = m.subjectBrightness { print(String(format: "Subject %.3f · edges %.3f", tone, m.subjectEnergy)) }
        print("Single frame, assumed continuous AE/AF, ±2 EV, flash off, no motion history")
        switch decision {
        case .wait: print("Wait")
        case .keep(let reason): print("Keep", reason)
        case .offer(let suggestion): print("Offer", suggestion.title, suggestion.action)
        }
    }

    static func sheet(_ images: [CGImage], to url: URL, cell: Int = 300) throws {
        let width = cell * images.count
        guard let ctx = CGContext(data: nil, width: width, height: cell, bitsPerComponent: 8,
                                  bytesPerRow: 4 * width, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw CocoaError(.fileWriteUnknown) }
        ctx.interpolationQuality = .high
        for (i, image) in images.enumerated() {
            let scale = Double(cell - 10) / Double(max(image.width, image.height))
            let w = Double(image.width) * scale, h = Double(image.height) * scale
            ctx.draw(image, in: CGRect(x: Double(i * cell + cell / 2) - w / 2, y: Double(cell / 2) - h / 2, width: w, height: h))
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

extension Analyze {
    static func review(_ files: [URL], previous: [String] = []) throws {
        guard !files.isEmpty else { throw CocoaError(.fileReadInvalidFileName) }
        let directory = URL(fileURLWithPath: ".build/comparisons").appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        print("Comparison sheets in", directory.path)
        for (i, file) in files.enumerated() {
            try autoreleasepool {
                let bytes = try Data(contentsOf: file)
                guard let src = CGImageSourceCreateWithData(bytes as CFData, nil), PhotoRenderer.supports(src) else {
                    print("Unsupported", file.lastPathComponent)
                    return
                }
                let input = try PhotoRenderer.thumbnail(src, limit: 2048)
                let start = ProcessInfo.processInfo.systemUptime
                let report = try StyleAdvisor.evaluate(input, intent: PhotoIntent(bias: StillMetadata(source: src).bias ?? 0))
                let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
                let original = report.original
                let m = original.metrics
                print(i + 1, file.lastPathComponent, report.original.photo.verdict.rawValue, report.evaluated,
                      report.suggestions.map { $0.goal.rawValue }, String(format: "%.1f ms", elapsed))
                print(String(format: "  p05 %.2f p95 %.2f mean %.2f sd %.2f local %.2f bright %.2f cast %.2f chroma %.2f",
                             original.low, original.high, m.brightness, m.contrast, m.localContrast, original.bright,
                             original.cast, original.chroma), original.photo.strength?.technique.rawValue ?? "")
                let base = try PhotoRenderer.resized(input, limit: 1440)
                print("  Choices", report.options.map { $0.goal.rawValue })
                for note in report.reviewNotes { print("  ", note) }
                if !previous.isEmpty {
                    try comparison(base, index: i + 1, name: file.lastPathComponent, previous: previous,
                                   report: report, directory: directory)
                }
                var images = [base]
                for (j, idea) in report.suggestions.enumerated() {
                    let preview = try PhotoRenderer.render(base, recipe: idea.recipe)
                    let exportStart = ProcessInfo.processInfo.systemUptime
                    let data = try PhotoExport.jpeg(original: bytes, recipe: idea.recipe)
                    let time = (ProcessInfo.processInfo.systemUptime - exportStart) * 1000
                    let url = directory.appendingPathComponent("\(i+1)-\(j+1).jpg")
                    try data.write(to: url)
                    guard let output = CGImageSourceCreateWithData(data as CFData, nil) else { throw EditError.encode }
                    let result = try PhotoRenderer.thumbnail(output, limit: 2048)
                    guard let a = LumaGrid(preview), let b = LumaGrid(result) else { throw EditError.render }
                    let error = zip(a.colors, b.colors).reduce(0.0) { sum, pair in
                        let d = pair.0 - pair.1
                        return sum + abs(d.x) + abs(d.y) + abs(d.z)
                    } / Double(a.colors.count * 3)
                    images += [preview, result]
                    print("  Export", idea.recipe.description, StillMetadata(source: output).summary,
                          String(format: "%.1f ms · mean RGB difference %.5f", time, error))
                }
                try sheet(images, to: directory.appendingPathComponent("\(i+1).jpg"), cell: 410)
            }
        }
    }
}

extension Analyze {
    static func comparison(_ input: CGImage, index: Int, name: String, previous: [String],
                           report: EditReport, directory: URL) throws {
        guard let row = previous.firstIndex(where: { $0.hasPrefix("\(index) \(name) ") })
        else { throw CocoaError(.fileReadCorruptFile) }
        let old = URL(fileURLWithPath: String(previous[0].dropFirst("Comparison sheets in ".count)))
            .appendingPathComponent("\(index)-1.jpg")
        let source = try PhotoRenderer.resized(input, limit: 420)
        var cells: [(CGImage, String, String)] = [(source, "Original", name)]
        if previous[row].contains("[]") {
            cells.append((source, "Stage 6 · Original", "No suggestion"))
        } else {
            guard let data = CGImageSourceCreateWithURL(old as CFURL, nil), previous.indices.contains(row + 2),
                  previous[row + 2].contains("Export") else { throw CocoaError(.fileReadCorruptFile) }
            cells.append((try PhotoRenderer.thumbnail(data, limit: 420), "Stage 6 · Export", previous[row + 2]))
        }
        if report.recommendation == nil { cells.append((source, "Stage 6.5 · Original", report.keep)) }
        for idea in report.options + report.rejected {
            let rejected = report.rejected.contains { $0.goal == idea.goal }
            let role = rejected ? "Rejected" : report.recommendation?.goal == idea.goal ? "Stage 6.5" : "Optional"
            let note = report.reviewNotes.first { $0.hasPrefix(idea.goal.rawValue + " —") } ?? idea.evidence
            let image = try PhotoRenderer.render(source, recipe: idea.recipe)
            cells.append((image, "\(role) · \(idea.goal.rawValue)", idea.recipe.description + "\n" + note))
        }
        try drawSheet(cells, to: directory.appendingPathComponent("\(index)-review.jpg"))
    }

    static func drawSheet(_ cells: [(CGImage, String, String)], to url: URL) throws {
        let width = 3 * 420, height = ((cells.count + 2) / 3) * 480
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw EditError.render }
        ctx.interpolationQuality = .high
        func text(_ string: String, _ rect: CGRect, title: Bool) {
            let font = CTFontCreateWithName((title ? "HelveticaNeue-Bold" : "HelveticaNeue") as CFString, title ? 17 : 14, nil)
            let line = NSAttributedString(string: string, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: title ? 1 : 0.8, alpha: 1)])
            let frames = CTFramesetterCreateWithAttributedString(line)
            CTFrameDraw(CTFramesetterCreateFrame(frames, CFRange(), CGPath(rect: rect, transform: nil), nil), ctx)
        }
        for (i, cell) in cells.enumerated() {
            let x = Double(i % 3 * 420), y = Double(height - (i / 3 + 1) * 480)
            let scale = min(400 / Double(cell.0.width), 335 / Double(cell.0.height))
            let w = Double(cell.0.width) * scale, h = Double(cell.0.height) * scale
            ctx.draw(cell.0, in: CGRect(x: x + (420 - w) / 2, y: y + 132 + (335 - h) / 2, width: w, height: h))
            text(cell.1, CGRect(x: x + 12, y: y + 96, width: 396, height: 27), title: true)
            text(cell.2, CGRect(x: x + 12, y: y + 4, width: 396, height: 91), title: false)
        }
        guard let image = ctx.makeImage(), let out = CGImageDestinationCreateWithURL(
            url as CFURL, "public.jpeg" as CFString, 1, nil)
        else { throw EditError.encode }
        CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: 0.94] as CFDictionary)
        guard CGImageDestinationFinalize(out) else { throw EditError.encode }
    }
}
