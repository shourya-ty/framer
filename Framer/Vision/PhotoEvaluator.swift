import Foundation
import CoreGraphics

enum Evaluation: Sendable {
    case discovery(Discovery)
    case alignment(GuideMatch)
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
            if let target {
                guard let grid = LumaGrid(image) else { return .alignment(.lost) }
                return .alignment(
                    target.match(grid, zoom: zoom, faces: subjects.filter { $0.kind == .face }.map(\.box)))
            }
            let result = CandidateSearch().discover(
                image: image, subjects: subjects, source: source,
                explore: mode == .guide, budget: budget, optics: mode == .guide ? optics : nil,
                score: AestheticModel.score)
            return result.map(Evaluation.discovery)
        }
    }
}
