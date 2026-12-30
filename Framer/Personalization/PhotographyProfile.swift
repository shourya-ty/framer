import Foundation

// Fixed vocabulary only. Keys identify controls, never images or people.
enum TasteAxis {
    typealias Goal = EditSuggestion.Goal
    static let styles: [Goal] = [.natural, .cinematic, .film, .moody, .vibrant, .mono]
    static let controls: [EditControl] = [.contrast, .warmth, .saturation, .vibrance]
    static let framing = "span"
    static func look(_ goal: Goal) -> String { "look." + goal.rawValue }
    static func amount(_ goal: Goal) -> String { "amount." + goal.rawValue }
    static func manual(_ control: EditControl, _ style: Goal? = nil) -> String {
        (style?.rawValue ?? "manual") + "." + control.rawValue
    }
    static let valid = Set([framing] + controls.map { manual($0) } + styles.flatMap { goal in
        [look(goal), amount(goal)] + controls.map { manual($0, goal) }
    })
}

struct PreferenceSignal: Sendable {
    var span: Double?
    var edits: [String: Double] = [:]
    var weight = 1.0

    // Only called for an explicit save. Zero for an available alternative is
    // an opportunity count, never a vote against its color or tone.
    init(span: Double? = nil, recipe: EditRecipe? = nil, offered: [EditSuggestion.Goal] = [],
         starred: EditSuggestion.Goal? = nil) {
        self.span = span
        guard let recipe, !recipe.isOriginal, recipe.style?.corrective != true else { return }
        let looks = offered.filter { !$0.corrective }
        let chosen = recipe.style
        if let chosen, recipe.hasVisibleTreatment, looks.contains(chosen) {
            if looks.count > 1 {
                for goal in looks { edits[TasteAxis.look(goal)] = goal == chosen ? 1 : 0 }
            }
            edits[TasteAxis.amount(chosen)] = recipe.amount
            if starred == chosen || looks.first == chosen { weight = 0.65 }
        }
        for control in TasteAxis.controls {
            guard let delta = recipe.manualDelta(control), abs(delta) >= 4 else { continue }
            let direction = delta > 0 ? 1.0 : -1.0
            if let chosen, edits[TasteAxis.amount(chosen)] != nil {
                edits[TasteAxis.manual(control, chosen)] = direction
            } else if chosen == nil {
                edits[TasteAxis.manual(control)] = direction
            }
        }
    }
}

struct PreferenceEvidence: Codable, Sendable {
    var mass = 0.0
    var total = 0.0
    var squares = 0.0

    mutating func decay() {
        mass *= 0.94
        total *= 0.94
        squares *= 0.94
    }

    mutating func add(_ value: Double, weight: Double) {
        mass += weight
        total += value * weight
        squares += value * value * weight
    }

    var mean: Double { mass > 0 ? total / mass : 0 }
    var established: Bool { mass >= 3.5 && abs(mean) >= 0.6 }
    var influence: Double { established ? total / (mass + 4) : 0 }
    var strength: Double? {
        guard mass >= 3.5, (0.15...0.92).contains(mean),
              squares / mass - mean * mean <= 0.0144 else { return nil }
        return (mean * 100).rounded() / 100
    }

    var valid: Bool {
        (0...17).contains(mass) && abs(total) <= mass + 1e-8 &&
        (0...(mass + 1e-8)).contains(squares) && total * total <= squares * mass + 1e-7
    }
}

struct PhotographyProfile: Codable, Sendable {
    var axes: [String: PreferenceEvidence] = [:]
    // Two aggregate rate limits survive relaunch. No event log.
    var lastGuide: Double?
    var lastEdit: Double?

    subscript(_ key: String) -> PreferenceEvidence { axes[key] ?? PreferenceEvidence() }

    var valid: Bool {
        axes.allSatisfy { TasteAxis.valid.contains($0.key) && $0.value.valid } &&
            [lastGuide, lastEdit].compactMap { $0 }.allSatisfy { (0...32_503_680_000).contains($0) }
    }

    mutating func learn(_ signal: PreferenceSignal, now: Double) {
        func eligible(_ last: Double?) -> Bool {
            guard let last else { return true }
            return now < last || now - last >= 90
        }
        if let span = signal.span, eligible(lastGuide) {
            lastGuide = now
            axes[TasteAxis.framing, default: .init()].decay()
            axes[TasteAxis.framing, default: .init()].add(span, weight: 0.75)
        }
        if !signal.edits.isEmpty, eligible(lastEdit) {
            lastEdit = now
            for key in axes.keys where key != TasteAxis.framing { axes[key]?.decay() }
            for (key, value) in signal.edits {
                axes[key, default: .init()].add(value, weight: signal.weight)
            }
        }
    }

    var summary: [String] {
        var lines: [String] = []
        let framing = self[TasteAxis.framing].influence
        if framing != 0 {
            lines.append(framing > 0 ? "You often keep the wider Guide frame." : "You often follow Guide in for a closer frame.")
        }
        for goal in TasteAxis.styles {
            if self[TasteAxis.look(goal)].influence > 0 { lines.append("You often save the \(goal.rawValue) look.") }
            if self[TasteAxis.amount(goal)].strength != nil { lines.append("You often soften the \(goal.rawValue) look.") }
        }
        for style in [nil] + TasteAxis.styles.map(Optional.some) {
            for control in TasteAxis.controls {
                let score = self[TasteAxis.manual(control, style)].influence
                guard score != 0 else { continue }
                let context = style.map { " with \($0.rawValue)" } ?? " in manual edits"
                lines.append("You often \(score > 0 ? "increase" : "reduce") \(control.rawValue.lowercased())\(context).")
            }
        }
        return lines
    }
}
