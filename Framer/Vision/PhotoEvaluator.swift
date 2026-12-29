import Foundation
import CoreGraphics

enum Evaluation: Sendable {
    case discovery(Discovery)
    case alignment(GuideMatch, CaptureEvidence?)

    var evidence: CaptureEvidence? {
        switch self {
        case .discovery(let discovery): discovery.captureEvidence
        case .alignment(_, let evidence): evidence
        }
    }
}

// Separate from AVFoundation and the high-rate Vision delegate. Actor
// serialization bounds compute even across cancellation and mode changes.
actor PhotoEvaluator {
    func evaluate(
        image: CGImage, subjects: [Placement], source: CGSize,
        mode: CameraMode, budget: Int, target: FramingTarget?, zoom: Double, optics: GuideOptics = .preview
    ) -> Evaluation? {
        guard mode.analyzes, !Task.isCancelled else { return nil }
        return autoreleasepool {
            guard let grid = LumaGrid(image) else { return nil }
            if let target {
                let match = target.match(grid, zoom: zoom, faces: subjects.filter { $0.kind == .face }.map(\.box))
                let evidence =
                    match.cue == .aligned
                    ? CaptureEvidence(
                        grid: grid, subjects: subjects, strong: target.item.assessment.verdict == .strong,
                        intention: target.item.idea) : nil
                return .alignment(match, evidence)
            }
            guard
                var result = CandidateSearch().discover(
                    image: image, subjects: subjects, source: source,
                    explore: mode == .guide, budget: budget, optics: mode == .guide ? optics : nil,
                    inputGrid: grid, score: AestheticModel.score)
            else { return nil }
            if mode == .coach {
                result.captureEvidence = CaptureEvidence(
                    grid: grid, subjects: subjects,
                    strong: result.original.verdict == .strong, measured: result.original.metrics)
            }
            return .discovery(result)
        }
    }
}
