import Foundation

// Build with Tools/analyze. This uses the app's actual still-image path.
@main
enum Analyze {
    static func main() throws {
        let url = CommandLine.arguments.dropFirst().first.map { URL(fileURLWithPath: $0) }
        let scene = try TestImage(url: url).observation
        let layout = CompositionAnalyzer().analyze(scene, viewport: scene.imageSize)
        print(String(format: "Vision %.1f ms · %d visible subjects", scene.latencyMS, layout.subjects.count))
        for subject in layout.subjects {
            print(subject.kind.rawValue, subject.box, String(format: "thirds %.2f", subject.alignment))
        }
        if let horizon = layout.horizon {
            print(String(format: "Horizon correction %+.1f° clockwise", horizon.clockwiseDegrees))
        }
        if let advice = RecommendationEngine().best(for: layout) {
            print(advice.text, advice.measurement)
        }
        if !scene.failures.isEmpty { print("Unavailable requests", scene.failures) }
    }
}
