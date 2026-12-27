import Foundation

enum CameraMode: String, CaseIterable, Sendable {
    case photo = "Photo", coach = "Coach", explore = "Explore"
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
    let explanation: String
    let competingRegions: Int
    let saliencyCenter: CGPoint?
    let placement: Placement?

    init(metrics m: SceneMetrics, subjects: [Placement], learned: AestheticSignal?) {
        metrics = m
        self.learned = learned
        let primary = subjects.first
        placement = primary
        let weight = subjects.reduce(0.0) { $0 + $1.strength }
        let sx = subjects.reduce(0.0) { $0 + $1.center.x * $1.strength }
        let sy = subjects.reduce(0.0) { $0 + $1.center.y * $1.strength }
        saliencyCenter = weight > 0 ? CGPoint(x: sx / weight, y: sy / weight) : nil
        let rivals = subjects.dropFirst().filter {
            $0.kind == .salient && $0.strength >= (primary?.strength ?? 0) * 0.45 &&
            $0.box.iou(primary?.box ?? .zero) < 0.1
        }.count
        competingRegions = rivals
        let crowding = rivals >= 2 && m.backgroundEdges > 0.115 && m.borderEnergy > 0.29 &&
            m.repetition < 0.60 && m.symmetry < 0.62
        // Objectness may pick one petal or patch of texture at the edge of
        // an intentional close-up. Require stronger evidence before correcting it.
        let cramped = primary?.nearBoundary == true &&
            (primary?.kind == .face || ((learned?.overall ?? 0) < 0.50 && (primary?.box.area ?? 0) < 0.55))
        framingRisk = max(cramped ? 0.75 : 0, crowding ? 0.8 : 0)
        let placed = primary.map { $0.centered || $0.distance <= 0.065 } ?? false
        let pattern = m.repetition > 0.72 && m.localContrast > 0.05
        let mirror = m.symmetry > 0.72 && m.balance > 0.76
        let quiet = m.quietArea > 0.64 && primary != nil && !cramped
        let balanced = m.balance > 0.80 && m.contrast > 0.07
        let composition = placed || pattern || mirror || quiet
        // Utility remains diagnostic only. Negative model values never veto
        // intentional styles, nor do darkness and low detail imply failure.
        let positive = min(1, max(0, learned?.overall ?? 0) / 0.55)
        let support = (composition ? 0.36 : 0) + (balanced ? 0.18 : 0)
        appeal = min(1, support + 0.46 * positive)
        if !m.hasStructure && primary == nil {
            verdict = .uncertain
            explanation = ""
        } else if !cramped && !crowding && m.hasStructure &&
                    (appeal >= 0.60 || (composition && balanced && (mirror || pattern || quiet)) ||
                     (positive > 0.92 && balanced)) {
            verdict = .strong
            if pattern { explanation = "Repeating edges give the frame rhythm." }
            else if mirror { explanation = "The mirrored tones feel balanced." }
            else if quiet { explanation = "Open space sets the subject apart." }
            else if placed { explanation = primary?.centered == true ? "The subject holds the center." : "The subject sits on a third." }
            else if subjects.filter({ $0.kind == .face }).count >= 2 {
                explanation = "The faces share a balanced frame."
            } else if m.contrast > 0.23 {
                explanation = "Light and dark give the frame contrast."
            } else if m.quietArea > 0.55 {
                explanation = "Quiet areas offset the detail."
            } else { explanation = "Visual weight is balanced. Ready to capture." }
        } else if cramped || crowding {
            verdict = cramped && crowding ? .improve : .promising
            explanation = cramped ? "Leave more room at the subject’s edge." : "Try isolating one of the competing regions."
        } else if composition || balanced || positive > 0.4 || primary != nil {
            verdict = .promising
            if pattern { explanation = "Try filling the frame with the repeating edges." }
            else if mirror { explanation = "Keep the mirrored tones in balance." }
            else if placed { explanation = primary?.centered == true ? "The subject holds the center." : "The subject sits on a third." }
            else if quiet { explanation = "Open space separates the subject." }
            else if balanced { explanation = "Detail is spread across the frame." }
            else { explanation = "" }
        } else {
            verdict = .uncertain
            explanation = ""
        }
    }
}

struct VerdictFilter {
    private(set) var current: PhotoAssessment?
    private var pending: Verdict?
    private var previousReason = ""
    private var streak = 0

    mutating func update(_ next: PhotoAssessment) {
        if next.verdict == .uncertain { self = VerdictFilter(); return }
        if pending == next.verdict { streak += 1 }
        else { pending = next.verdict; streak = 1 }
        let required = current?.verdict == .strong ? 3 : 2
        if next.verdict == current?.verdict {
            if next.explanation == previousReason { current = next }
        } else if streak >= required { current = next }
        previousReason = next.explanation
    }
}
