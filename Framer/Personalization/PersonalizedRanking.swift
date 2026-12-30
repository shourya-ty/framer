import Foundation

extension PhotographyProfile {
    static func span(_ item: Opportunity) -> Double? {
        if item.rect == .frame { return 1 }
        return item.rect.width <= 0.80 ? -1 : nil
    }

    // Only reorder a near tie between two distinct framings. The original
    // score and every candidate (including fallback after Skip) stay intact.
    func guide(_ choices: [Opportunity]) -> [Opportunity] {
        let preference = self[TasteAxis.framing].influence
        guard preference != 0, let best = choices.first, let span = Self.span(best),
              span * preference < 0,
              let index = choices.firstIndex(where: {
                  Self.span($0) == -span && best.gain - $0.gain < 0.035 * abs(preference)
              }) else { return choices }
        var result = choices
        result.insert(result.remove(at: index), at: 0)
        return result
    }

    func bonus(_ idea: EditSuggestion) -> Double {
        guard !idea.goal.corrective else { return 0 }
        var value = 0.065 * self[TasteAxis.look(idea.goal)].influence
        for control in TasteAxis.controls {
            let adjustment = idea.recipe[control]
            guard abs(adjustment) >= 3 else { continue }
            let direction = adjustment > 0 ? 1.0 : -1.0
            let manual = self[TasteAxis.manual(control)].influence
            value += direction * manual * 0.018
            // Repeatedly undoing part of this look reduces its advantage.
            let paired = self[TasteAxis.manual(control, idea.goal)].influence
            value += min(0, direction * paired) * 0.016
        }
        return min(0.07, max(0, value))
    }

    func looks(_ report: EditReport) -> EditReport {
        guard !axes.isEmpty, !report.merits.isEmpty else { return report }
        var result = report
        let creative = report.options.filter { report.merits[$0.goal] != nil && !$0.goal.corrective }
        let scores = creative.map { report.merits[$0.goal, default: 0] + bonus($0) }
        let sorted = creative.indices.sorted { scores[$0] > scores[$1] }.map { creative[$0] }
        var next = sorted.makeIterator()
        result.options = report.options.map { idea in
            guard !idea.goal.corrective, report.merits[idea.goal] != nil else { return idea }
            return next.next() ?? idea
        }
        // Never create a star, relax the original threshold or move a fix.
        if let star = report.recommendation, !star.goal.corrective,
           let winner = sorted.first, report.merits[winner.goal, default: 0] >= 0.69 {
            result.suggestions = [winner]
        }
        return result
    }
}
