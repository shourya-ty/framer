import Foundation

struct Recommendation: Equatable {
    enum Kind: Equatable {
        case space, clockwise, counterclockwise, left, right, up, down, centered, aligned, level
    }
    let kind: Kind
    let priority: Int
    let text: String
    let measurement: String
}

struct RecommendationEngine {
    var rotateAt = 2.5
    var levelWithin = 1.0
    var adjustBeyond = 0.10
    var praiseAt = 0.04

    func best(for composition: Composition) -> Recommendation? {
        var options: [Recommendation] = []
        if let angle = composition.horizon?.clockwiseDegrees {
            let reason = String(format: "Horizon correction %.1f°", abs(angle))
            if abs(angle) >= rotateAt {
                let direction = angle > 0 ? "clockwise" : "counterclockwise"
                options.append(Recommendation(kind: angle > 0 ? .clockwise : .counterclockwise, priority: 90,
                    text: "Rotate slightly \(direction) to level the scene.", measurement: reason))
            } else if abs(angle) <= levelWithin {
                options.append(Recommendation(kind: .level, priority: 10, text: "The scene appears level.", measurement: reason))
            }
        }
        if let subject = composition.primary, let tip = advice(for: subject) { options.append(tip) }
        return options.max { $0.priority < $1.priority }
    }

    private func advice(for subject: Placement) -> Recommendation? {
        if subject.nearBoundary {
            return Recommendation(kind: .space, priority: 100, text: "Leave more space around the subject.",
                                   measurement: String(format: "Edge margin %.1f%%", subject.margin * 100))
        }
        if subject.centered {
            return Recommendation(kind: .centered, priority: 30, text: "A centered composition may work well here.",
                                   measurement: String(format: "Center (%.2f, %.2f)", subject.center.x, subject.center.y))
        }
        let reason = String(format: "Distance to thirds %.3f", subject.distance)
        if subject.distance <= praiseAt {
            return Recommendation(kind: .aligned, priority: 30, text: "Subject aligned with the thirds grid.", measurement: reason)
        }
        guard subject.distance >= adjustBeyond else { return nil }
        let x = subject.nearestThird.x - subject.center.x
        let y = subject.nearestThird.y - subject.center.y
        let direction: (Recommendation.Kind, String)
        if abs(x) >= abs(y) {
            direction = x < 0 ? (.left, "left") : (.right, "right")
        } else {
            direction = y < 0 ? (.up, "up") : (.down, "down")
        }
        return Recommendation(kind: direction.0, priority: 60,
                               text: "Try placing the subject farther \(direction.1).", measurement: reason)
    }
}

// Require consecutive agreement. A brief change of direction retains the
// previous suggestion, but losing its supporting observation clears it.
struct GuidanceFilter {
    let requiredMatches = 3
    private(set) var current: Recommendation?
    private var pending: Recommendation.Kind?
    private var count = 0
    private var disagreements = 0
    private var last: Placement?
    private var angles: [Double] = []

    mutating func update(_ composition: Composition, engine: RecommendationEngine) -> (Recommendation?, Double?) {
        let subject = composition.primary
        if let a = last, let b = subject,
           a.kind != b.kind || hypot(a.center.x - b.center.x, a.center.y - b.center.y) > 0.18 {
            clearAdvice()
        }
        last = subject
        if let degrees = composition.horizon?.clockwiseDegrees {
            angles.append(degrees)
            angles = Array(angles.suffix(requiredMatches))
        } else {
            angles.removeAll()
        }
        let stableAngle: Double?
        if angles.count == requiredMatches, let low = angles.min(), let high = angles.max(), high - low <= 1.5 {
            stableAngle = angles.reduce(0, +) / Double(angles.count)
        } else {
            stableAngle = nil
        }

        if let current {
            switch current.kind {
            case .level, .clockwise, .counterclockwise:
                if stableAngle == nil { clearAdvice() }
            default:
                if subject == nil { clearAdvice() }
            }
        }
        let stable = stableAngle.flatMap { Horizon(radians: $0 * .pi / 180, confidence: composition.horizon?.confidence ?? 0) }
        let candidate = engine.best(for: Composition(subjects: composition.subjects, horizon: stable))
        if pending == candidate?.kind { count += 1 }
        else { pending = candidate?.kind; count = 1 }

        if count >= requiredMatches || candidate?.kind == current?.kind {
            current = candidate
            disagreements = 0
        } else {
            disagreements += 1
            if disagreements >= requiredMatches { current = nil }
        }
        return (current, stableAngle)
    }

    private mutating func clearAdvice() {
        current = nil
        pending = nil
        count = 0
        disagreements = 0
    }
}

extension RecommendationEngine {
    // Raw placement prompts remain available to diagnostics and the Stage 3
    // comparison. Coach only interrupts a verdict for a corroborated correction.
    func coaching(_ value: PhotoAssessment, stableAngle: Double?) -> String? {
        guard value.verdict != .strong, value.verdict != .uncertain else { return nil }
        if let action = value.action { return action }
        guard let angle = stableAngle, (4...13).contains(abs(angle)), value.strength == nil,
              value.metrics.horizontalEdges > 0.62, value.metrics.localContrast > 0.035 else { return nil }
        let direction = angle > 0 ? "clockwise" : "counterclockwise"
        return "Roll \(direction) a little to level the horizontal edges."
    }
}
