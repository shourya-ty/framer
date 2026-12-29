import Foundation

enum CameraMode: String, CaseIterable, Codable, Sendable {
    case photo = "Photo", coach = "Coach", guide = "Guide"
    var analyzes: Bool { self != .photo }
}

struct AestheticSignal: Sendable {
    let overall: Double
    let utility: Bool
}

enum Verdict: String, Sendable {
    case strong = "Strong shot"
    case promising = "Promising shot"
    case improve = "Needs improvement"
    case uncertain = "Still assessing"
}

struct PhotoAssessment: Sendable {
    let metrics: SceneMetrics
    let learned: AestheticSignal?
    let appeal: Double
    let framingRisk: Double
    let verdict: Verdict
    private(set) var explanation: String
    let competingRegions: Int
    let saliencyCenter: CGPoint?
    let placement: Placement?

    let observations: [TechniqueEvidence]
    let strength: TechniqueEvidence?
    private(set) var action: String?
    private(set) var suggestedTrim: CGRect?
    private(set) var why: String

    init(
        metrics m: SceneMetrics, subjects: [Placement], learned: AestheticSignal?,
        evidence: [TechniqueEvidence]? = nil
    ) {
        let detected = evidence ?? TechniqueEvidence.observations(m, subjects: subjects)
        observations = detected.sorted { $0.strength > $1.strength }
        let leading = observations.first {
            if $0.technique == .detail {
                return subjects.isEmpty && m.localContrast > 0.20 && m.fineDetail > 0.27 && m.balance > 0.80
            }
            return $0.strength >= 0.60
        }
        strength = leading
        metrics = m
        self.learned = learned
        let primary = subjects.first
        placement = primary
        let weight = subjects.reduce(0.0) { $0 + $1.strength }
        let sx = subjects.reduce(0.0) { $0 + $1.center.x * $1.strength }
        let sy = subjects.reduce(0.0) { $0 + $1.center.y * $1.strength }
        saliencyCenter = weight > 0 ? CGPoint(x: sx / weight, y: sy / weight) : nil
        let rivals = subjects.dropFirst().filter {
            $0.kind == .salient && $0.strength >= (primary?.strength ?? 0) * 0.45
                && $0.box.iou(primary?.box ?? .zero) < 0.1
        }.count
        competingRegions = rivals
        let relationship = detected.contains {
            [.pattern, .symmetry, .contrast, .color, .lines, .enclosure].contains($0.technique) && $0.strength > 0.69
        }
        let crowding = rivals >= 2 && m.backgroundEdges > 0.115 && m.borderEnergy > 0.29 && !relationship
        let cramped =
            primary.map {
                $0.nearBoundary
                    && ($0.kind == .face || crowding
                        || (!relationship && m.subjectContrast > 0.14 && m.subjectEnergy > 1.4 * m.backgroundEdges
                            && (learned?.overall ?? 0) < 0.5 && (0.045..<0.30).contains($0.box.area)))
            } ?? false
        framingRisk = max(cramped ? 0.75 : 0, crowding ? 0.8 : 0)
        let balanced = m.balance > 0.80 && m.contrast > 0.07
        let positive = min(1, max(0, learned?.overall ?? 0) / 0.55)
        // One well-supported interpretation can stand on its own. Further
        // techniques neither accumulate points nor incur missing-rule costs.
        appeal = min(1, 0.36 * (leading?.strength ?? 0) + (balanced ? 0.18 : 0) + 0.46 * positive)
        let compellingStructure = detected.contains {
            [.pattern, .minimal, .symmetry, .enclosure, .contrast, .color, .light].contains($0.technique)
                && $0.strength >= 0.76
        }
        let strong =
            m.hasStructure
            && (appeal >= 0.60 || (balanced && compellingStructure && (learned?.overall ?? 0) >= -0.20)
                || (positive > 0.92 && balanced))
        let faceInShade = primary?.kind == .face && (primary?.box.area ?? 0) > 0.018
            && (m.subjectBrightness ?? 1) < 0.24 && m.brightness > 0.46 && m.subjectContrast > 0.28
        let lostOutline = primary?.kind == .face && m.subjectContrast < 0.055
            && m.backgroundEdges > 0.15 && m.backgroundEdges > m.subjectEnergy * 1.55
        let improvement: String?
        if !m.hasStructure {
            verdict = .uncertain
            improvement = nil
        } else if cramped || crowding {
            verdict = cramped && crowding ? .improve : .promising
            improvement =
                cramped
                ? "Leave a little room at the subject’s edge." : "Try a simpler background to separate the subject."
        } else if !strong && (faceInShade || lostOutline) {
            verdict = .promising
            improvement = faceInShade ? "Try more light on the face." : "Find a quieter backdrop for the face."
        } else {
            verdict =
                strong
                ? .strong : (leading != nil || balanced || positive > 0.4 || primary != nil ? .promising : .uncertain)
            improvement = nil
        }
        action = improvement
        if verdict == .uncertain {
            explanation = ""
            why = ""
        } else if let improvement {
            explanation = improvement
            if cramped {
                why = "The subject meets the edge. A little space would keep its outline from merging with the border."
            } else if crowding {
                why = "Several areas compete for attention. A calmer background would help the subject stand out."
            } else if faceInShade {
                why = "The face is much darker than the scene around it. More light could bring out the expression."
            } else {
                why = "The background has more detail than the face and a similar brightness. A quieter area behind the face can help it stand out."
            }
        } else if let leading {
            explanation = leading.reason
            why = leading.technique.why
        } else if balanced {
            explanation =
                m.contrast > 0.23 ? "Light and dark balance across the frame." : "Detail is spread across the frame."
            why = Technique.original.why
        } else {
            explanation = ""
            why = ""
        }
    }

    // Compare a single conservative trim against the current pixels. The
    // subject and every measured relationship must still fit comfortably.
    mutating func considerTrim(_ rect: CGRect, edge: String, alternative: SceneMetrics) {
        guard verdict == .promising, action == nil, strength == nil, metrics.borderEnergy > 0.36,
            alternative.balance > metrics.balance + 0.10,
            alternative.borderEnergy < metrics.borderEnergy - 0.09,
            alternative.contrast > 0.85 * metrics.contrast,
            alternative.localContrast > 0.72 * metrics.localContrast,
            observations.allSatisfy({ $0.technique == .detail || $0.regions.allSatisfy(rect.contains) })
        else { return }
        explanation = "Try trimming the busy " + edge + " edge."
        suggestedTrim = rect
        action = explanation
        why = "A slightly tighter view keeps the main detail and leaves fewer distractions along the border."
    }
}

struct VerdictFilter {
    private(set) var current: PhotoAssessment?
    private var pending: Verdict?
    private var previousReason = ""
    private var disagreements = 0
    private var streak = 0

    mutating func update(_ next: PhotoAssessment) {
        if next.verdict == .uncertain { self = VerdictFilter(); return }
        if pending == next.verdict && next.explanation == previousReason {
            streak += 1
        } else {
            pending = next.verdict
            streak = 1
        }
        let unchanged = current?.verdict == next.verdict && current?.explanation == next.explanation
        let required = current?.verdict == .strong && next.verdict != .strong ? 3 : 2
        if unchanged || streak >= required {
            current = next
            disagreements = 0
        } else {
            disagreements += 1
            if disagreements >= 3 { current = nil }
        }
        previousReason = next.explanation
    }
}
