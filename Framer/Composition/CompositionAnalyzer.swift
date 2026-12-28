import Foundation

struct CompositionScorer {
    var alignedRadius = 0.04
    var zeroRadius = 0.24
    var centeredRadius = 0.065
    var edgeMargin = 0.035

    func measure(_ box: CGRect, for subject: SubjectObservation) -> Placement {
        measure(box, kind: subject.kind, confidence: subject.confidence)
    }

    func measure(_ box: CGRect, kind: SubjectObservation.Kind, confidence: Double) -> Placement {
        let x = box.midX, y = box.midY
        let target = CGPoint(x: x <= 0.5 ? 1.0 / 3 : 2.0 / 3, y: y <= 0.5 ? 1.0 / 3 : 2.0 / 3)
        let distance = hypot(x - target.x, y - target.y)
        let span = max(Double.ulpOfOne, zeroRadius - alignedRadius)
        let score = max(0, min(1, (zeroRadius - distance) / span))
        let margin = min(box.minX, box.minY, 1 - box.maxX, 1 - box.maxY)
        return Placement(kind: kind, box: box, confidence: confidence,
                         nearestThird: target, distance: distance, alignment: score,
                         centered: hypot(x - 0.5, y - 0.5) <= centeredRadius,
                         margin: margin, nearBoundary: margin < edgeMargin)
    }
}

struct CompositionAnalyzer {
    var scorer = CompositionScorer()

    func analyze(_ scene: SceneObservation, viewport: CGSize) -> Composition {
        guard let converter = CoordinateConverter(upright: scene.imageSize, viewport: viewport)
        else { return Composition(subjects: [], horizon: nil) }
        let subjects = scene.subjects.compactMap { subject -> Placement? in
            guard subject.confidence >= (subject.kind == .face ? 0.55 : 0.35),
                  let box = converter.map(subject.visionBox) else { return nil }
            let area = box.width * box.height
            let visiblePart = subject.visionBox.intersection(converter.visible)
            let originalArea = subject.visionBox.width * subject.visionBox.height
            guard area >= 0.002, area <= 0.85,
                  visiblePart.width * visiblePart.height >= originalArea * 0.35 else { return nil }
            return scorer.measure(box, for: subject)
        }.sorted { a, b in
            if a.kind != b.kind { return a.kind == .face }
            if a.strength != b.strength { return a.strength > b.strength }
            if a.center.x != b.center.x { return a.center.x < b.center.x }
            return a.center.y < b.center.y
        }
        return Composition(subjects: subjects, horizon: scene.horizon)
    }
}

extension Placement {
    var nearestGolden: CGPoint {
        let division = (3 - sqrt(5.0)) / 2
        return CGPoint(x: center.x <= 0.5 ? division : 1 - division,
                       y: center.y <= 0.5 ? division : 1 - division)
    }

    var goldenDistance: Double { hypot(center.x - nearestGolden.x, center.y - nearestGolden.y) }
}
