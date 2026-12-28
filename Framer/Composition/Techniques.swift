import Foundation

enum Technique: String, Sendable, CaseIterable {
    case original = "As framed", centered = "Centered", thirds = "Thirds", golden = "Golden ratio"
    case symmetry = "Symmetry", minimal = "Space", wide = "Wide", detail = "Texture", pattern = "Rhythm"
    case accent = "Accent", surfaces = "Surfaces"
    case lines = "Leading lines", enclosure = "Framing", contrast = "Contrast", color = "Color", light = "Light"

    var abstractStudy: Bool { [.color, .accent, .surfaces, .pattern, .symmetry, .light].contains(self) }
    var placementOnly: Bool { self == .thirds || self == .golden || self == .centered }

    var reason: String {
        switch self {
        case .accent: "A small splash of color stands out against muted tones."
        case .surfaces: "Smooth space makes the nearby texture stand out."
        case .original: "The visual weight feels balanced."
        case .centered: "Even margins give the subject a steady center."
        case .thirds: "Placing the subject on a third leaves room beside it."
        case .golden: "The off-center subject balances the space beside it."
        case .symmetry: "Similar shapes on either side create balance."
        case .minimal: "Quiet space draws the eye to the subject."
        case .wide: "The wide frame gives horizontal edges room to run."
        case .detail: "Small changes in tone bring out the texture."
        case .pattern: "Repeating edges set up a visual rhythm."
        case .lines: "Converging edges lead the eye toward the detail."
        case .enclosure: "The outer edges frame the detail inside."
        case .contrast: "The two contrasting forms stand out together."
        case .color: "Two distinct colors play off each other."
        case .light: "Light and shade separate the focal area."
        }
    }

    var why: String {
        switch self {
        case .accent:
            "One compact patch carries much more color than its surroundings. Keeping some of that quieter area makes the color easier to spot."
        case .surfaces:
            "One part of the picture has many fine edges and the other has very few. Their shared boundary makes that change of texture easier to see."
        case .original: "The main areas of detail balance each other around the center of the picture."
        case .centered:
            "The space on opposite sides is similar and the detail balances around the subject. The background can be asymmetric."
        case .thirds:
            "The subject falls near a thirds crossing. The larger side gives the surroundings a role in the picture."
        case .golden:
            "The subject sits near a golden-ratio crossing, a little closer to the middle than a third. The surrounding detail balances that offset."
        case .symmetry:
            "Both tone and edge positions echo across an axis. Leaving comparable room on either side makes that echo easier to see."
        case .minimal:
            "The area outside the subject has few competing edges. Closing in would reduce the contrast between the small focal area and its surroundings."
        case .wide: "The strongest changes in tone run across the view. A broad frame keeps those bands connected."
        case .detail:
            "Several adjacent areas carry fine, high-contrast detail. Together they let the surface itself become the subject."
        case .pattern:
            "Several edges recur at similar intervals. Seeing the sequence together gives the eye a path through the picture."
        case .lines:
            "Two long edges narrow toward a detailed area. Including their wider ends makes the direction easier to follow."
        case .enclosure:
            "Continuous boundaries surround a contrasting interior with detail of its own. The margin outside helps separate the two."
        case .contrast:
            "Differences in tone, texture or scale are easier to see with both forms in view. Isolating one loses the comparison."
        case .color:
            "Two distinct colors stand out in separate parts of the frame. Each makes the other easier to notice."
        case .light:
            "A small area stands apart from the surrounding tones. The change in brightness gives the eye a place to settle."
        }
    }
}

// Geometry is expressed in the coordinate system of the assessed picture.
// Evidence estimates detection reliability. Fit describes how well THIS frame
// shows the relationship. Neither is an estimate of aesthetic quality.
struct TechniqueEvidence: Sendable {
    let technique: Technique
    let evidence: Double
    let fit: Double
    let regions: [CGRect]
    var strength: Double { evidence * fit }
    var reason: String {
        if technique == .color, regions.count == 2 {
            let a = regions[0], b = regions[1]
            if abs(a.midY - b.midY) > 0.38 { return "Color connects the top and bottom of the frame." }
            if abs(a.midX - b.midX) > 0.38 { return "The colors on opposite sides balance each other." }
        }
        if technique == .symmetry, let axis = regions.first {
            return axis.width < axis.height
                ? "Shapes echo each other across the center." : "The upper and lower halves echo each other."
        }
        if technique == .pattern, let gap = regions.first, min(gap.width, gap.height) < 0.04 {
            return "A break in the repeating edges catches the eye."
        }
        return technique.reason
    }

    init(_ technique: Technique, _ evidence: Double, _ fit: Double, _ regions: [CGRect] = []) {
        self.technique = technique
        self.evidence = min(1, max(0, evidence))
        self.fit = min(1, max(0, fit))
        self.regions = regions
    }

    static func observations(_ m: SceneMetrics, subjects: [Placement], aspect: Double = 1) -> [Self] {
        guard m.hasStructure else { return [] }
        var result: [Self] = []
        if let p = subjects.first, !p.nearBoundary {
            let confidence = min(1, p.confidence + 0.12)
            if p.centered, m.balance > 0.62, p.margin > 0.045 {
                let offset = hypot(p.center.x - 0.5, p.center.y - 0.5)
                let fit = 0.52 + 0.30 * m.balance + min(0.18, p.margin * 2) - 2 * offset
                result.append(Self(.centered, confidence, fit, [p.box]))
            } else if subjects.count < 3, m.balance > 0.69, min(p.goldenDistance, p.distance) <= 0.043 {
                let type: Technique = p.goldenDistance < p.distance ? .golden : .thirds
                result.append(
                    Self(type, confidence, 0.59 + 0.23 * m.balance - 2 * min(p.goldenDistance, p.distance), [p.box]))
            }
            if subjects.count == 1, p.box.area < 0.32, m.clearSurround > 0.70,
                m.backgroundEdges < 0.06, m.subjectContrast > 0.10 || m.subjectEnergy > max(0.08, m.backgroundEdges * 3)
            {
                result.append(
                    Self(.minimal, min(1, confidence + 0.06), 0.6 * m.clearSurround + 0.4 * (1 - p.box.area), [p.box]))
            }
        }
        if m.repetition > 0.67 {
            result.append(
                Self(
                    .pattern, m.repetition, min(1, 0.73 + m.localContrast * 3), m.interruption.map { [$0] } ?? [.frame])
            )
        }
        if m.symmetry > 0.70 {
            let axis =
                m.leftRight > m.topBottom
                ? CGRect(x: 0.49, y: 0, width: 0.02, height: 1)
                : CGRect(x: 0, y: 0.49, width: 1, height: 0.02)
            result.append(Self(.symmetry, m.symmetry, 0.6 + 0.4 * m.balance, [axis]))
        }
        if aspect > 1.18 && m.horizontalEdges > 0.58 {
            result.append(Self(.wide, m.horizontalEdges, 0.75 + 0.25 * m.balance, [.frame]))
        }
        if m.localContrast > 0.10 && m.fineDetail > 0.12 && m.balance > 0.64 {
            result.append(Self(.detail, min(1, m.localContrast / 0.18), 0.50 + 0.18 * m.balance, [.frame]))
        }
        return result
    }
}
