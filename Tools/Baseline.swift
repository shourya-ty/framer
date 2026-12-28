import Foundation
import ImageIO

// Compile against the Stage 3 tree, including its own metric definitions.
@main
enum Baseline {
    static func main() throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1])
        let paths = CommandLine.arguments.dropFirst(2).map { URL(fileURLWithPath: $0) }
        for (index, url) in (paths.isEmpty ? [nil] : paths.map(Optional.some)).enumerated() {
            try autoreleasepool {
                let sample = try TestImage(url: url)
                let size = sample.observation.imageSize
                let layout = CompositionAnalyzer().analyze(sample.observation, viewport: size)
                let subjects = SubjectTracker.candidates(layout.subjects)
                guard
                    let result = CandidateSearch().discover(
                        image: sample.image, subjects: subjects, source: size,
                        explore: true, budget: 4, score: AestheticModel.score)
                else { throw CocoaError(.fileReadUnknown) }
                let value = result.original
                var advice = value.explanation
                if value.verdict != .strong, value.framingRisk == 0,
                    let raw = RecommendationEngine().best(for: layout),
                    value.verdict == .uncertain || (raw.priority >= 60 && raw.kind != .space)
                {
                    advice = raw.text
                }
                let record = try StageComparison(
                    image: sample.image, verdict: value.verdict.rawValue, advice: advice,
                    choices: result.choices.map {
                        .init(rect: $0.rect, label: $0.technique.rawValue, reason: $0.technique.reason)
                    })
                try JSONEncoder().encode(record).write(to: directory.appendingPathComponent("\(index+1).json"))
            }
        }
    }
}
