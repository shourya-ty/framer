import Foundation
import CoreGraphics

// Display-referred samples. Hue statistics exclude near-neutral and very dark
// pixels. Opposing directions in the hue histogram need appreciable coverage.
struct Palette {
    var colorful = 0.0
    var intense = 0.0
    var separation = 0.0
    var warmth = 0.0
    var upperLight = 0.0
    var lowerLight = 0.0

    init(_ grid: LumaGrid) {
        var bins = [Double](repeating: 0, count: 12)
        let unit = 1 / Double(grid.values.count)
        for (i, rgb) in grid.colors.enumerated() {
            let tone = grid.values[i]
            if i < grid.values.count / 2 { upperLight += tone * 2 * unit } else { lowerLight += tone * 2 * unit }
            warmth += (rgb.x - rgb.z) * unit
            let spread = rgb.max() - rgb.min()
            if spread > 0.49 { intense += unit }
            guard spread > 0.09, tone > 0.08 else { continue }
            colorful += unit
            let angle = atan2(sqrt(3) * (rgb.y - rgb.z), 2 * rgb.x - rgb.y - rgb.z)
            bins[(Int((angle + .pi) * 6 / .pi) % 12)] += unit
        }
        for i in bins.indices {
            for offset in 3...6 {
                separation = max(separation, min(bins[i], bins[(i + offset) % 12]))
            }
        }
    }
}

enum StyleAdvisor {
    typealias Goal = EditSuggestion.Goal
    struct Candidate {
        let idea: EditSuggestion
        let fit: Double
    }

    static func candidates(_ a: EditEvidence, intent: PhotoIntent) -> [Candidate] {
        let m = a.metrics
        guard m.hasStructure, m.brightness > 0.085, m.brightness < 0.9 else { return [] }
        let p = Palette(a.grid)
        let face = a.hasFace || [.portrait, .environment, .group].contains(intent.idea)
        let colorStudy =
            [.accent, .color].contains(intent.idea)
            || (a.chroma > 0.12
                && a.photo.observations.contains { [.accent, .color].contains($0.technique) && $0.strength > 0.58 })
        let silhouette = intent.idea == .shadow || intent.idea == .light || (a.low < 0.05 && a.high > 0.76)
        let deliberate = abs(intent.bias) >= 0.025
        let texture = min(1, m.localContrast * 6)
        let depth = max(0, min(1, (0.28 - m.contrast) * 5))
        let shoulder = max(0, min(1, (a.high - 0.62) * 3))
        let structure = max(m.repetition, m.symmetry, abs(m.horizontalEdges - 0.5) * 2)
        let layers = min(1, abs(p.upperLight - p.lowerLight) * 3)
        let quiet = intent.idea == .minimal || a.photo.strength?.technique == .minimal
        var choices: [Candidate] = []
        func add(
            _ goal: Goal, _ score: Double, _ effect: String, _ evidence: String, _ limitation: String,
            _ controls: [EditControl: Double]
        ) {
            var recipe = EditRecipe()
            for (key, value) in controls { recipe[key] = value.rounded() }
            choices.append(
                Candidate(
                    idea: EditSuggestion(
                        goal: goal, recipe: recipe,
                        effect: effect, evidence: evidence, limitation: limitation), fit: score))
        }

        if !silhouette && !deliberate && m.shadows < 0.06 {
            let shade = max(0, min(1, (0.37 - (m.subjectBrightness ?? a.low)) * 4))
            add(
                .natural, 0.42 + 0.25 * shade + (face ? 0.13 : 0),
                "Open the darker tones without changing the palette.",
                "The middle tones leave room for a gentle lift.", "Check for noise in the shade.",
                [.shadows: 7 + 11 * shade, .highlights: -4 - 11 * shoulder, .contrast: depth * 9])
        }
        if !quiet && (m.shadows < 0.13 || silhouette) && m.contrast > 0.09 {
            let weight = face ? 0.55 : 1.0
            add(
                .cinematic, 0.48 + 0.22 * layers + 0.12 * shoulder + 0.10 * texture,
                "Deepen the middle tones and soften bright transitions.",
                "Light and shade form distinct areas.", "Watch for lost detail in the darkest areas.",
                [
                    .highlights: -(12 + 17 * shoulder) * weight,
                    .shadows: silhouette || deliberate ? 0 : (5 + 6 * shoulder) * weight,
                    .contrast: (9 + 20 * depth) * weight,
                    .saturation: face || colorStudy || silhouette ? 0 : -4 - 7 * p.colorful,
                ])
        }
        if !colorStudy && !silhouette && m.contrast > 0.105 && p.intense < 0.32 {
            add(
                .film, 0.43 + 0.23 * shoulder + 0.12 * p.colorful,
                "Soften the highlights and quiet the colors.",
                "The tonal spread leaves space for a softer transition.", "Fine texture may look softer.",
                [
                    .highlights: -8 - 13 * shoulder, .contrast: -5 - 10 * m.contrast,
                    .saturation: face ? -3 : -7 - 9 * min(1, a.chroma * 3),
                    .warmth: face || abs(p.warmth) > 0.12 ? 0 : max(0, 6 - 45 * p.warmth),
                ])
        }
        if !face && !quiet && !deliberate && m.brightness < 0.61 && m.shadows < 0.075 && a.low > 0.04 {
            add(
                .moody, 0.47 + 0.23 * layers + 0.14 * texture,
                "Emphasize the pools of light with deeper midtones.",
                "There is still detail in the darker tones.", "Small details in shadow may recede.",
                [
                    .shadows: -min(17, 5 + 60 * a.low), .contrast: 6 + 10 * depth,
                    .highlights: -6 - shoulder * 6, .saturation: colorStudy ? 0 : -7 - 8 * p.colorful,
                ])
        }
        if !face && !quiet && !silhouette && p.colorful > 0.09 && p.intense < 0.135 && a.saturated < 0.05
            && a.chroma < 0.30
        {
            add(
                .vibrant, 0.43 + min(0.35, p.separation * 4) + (colorStudy ? 0.10 : 0),
                "Bring the existing colors farther apart.",
                "There is color across the frame with room for more separation.",
                "Check that fine color differences still look natural.",
                [
                    .vibrance: 13 + 15 * (1 - p.intense / 0.135),
                    .saturation: 1 + 3 * max(0, 1 - a.chroma * 5), .highlights: -7 * shoulder,
                ])
        }
        if !intent.guided && intent.idea == nil && !colorStudy && !face && !quiet,
            a.chroma > 0.028, a.chroma < 0.23, p.separation < 0.09 || (a.chroma < 0.10 && structure > 0.70),
            m.contrast > 0.11, texture > 0.38 || structure > 0.57
        {
            add(
                .mono, 0.43 + 0.25 * structure + 0.24 * texture,
                "Let edges and shapes carry the picture in black and white.",
                "Luminance edges stand out without a dominant color pair.",
                "Similar tones may merge when their color disappears.",
                [
                    .saturation: -100, .contrast: 7 + 24 * depth,
                    .highlights: -5 - 12 * shoulder, .shadows: silhouette || deliberate ? 0 : 6 * shoulder,
                ])
        }
        return choices
    }

    static func distance(_ a: LumaGrid, _ b: LumaGrid) -> Double {
        guard !a.colors.isEmpty, a.colors.count == b.colors.count else { return 0 }
        var sum = 0.0
        for i in a.colors.indices {
            let d = a.colors[i] - b.colors[i]
            sum = sum + abs(d.x) + abs(d.y) + abs(d.z)
        }
        return sum / Double(a.colors.count * 3)
    }

    static func rejection(_ goal: Goal, before a: EditEvidence, after grid: LumaGrid, intent: PhotoIntent) -> String? {
        let x = a.metrics
        let y = grid.measure(.frame, subject: a.photo.placement?.box)
        let channel = Double(grid.colors.filter { $0.max() > 0.993 }.count) / Double(grid.values.count)
        if y.highlights > x.highlights + 0.003 || channel > a.saturated + 0.012 {
            return "highlight or channel clipping"
        }
        if y.shadows > x.shadows + 0.004 { return "shadow clipping" }
        let shift = y.brightness - x.brightness
        if abs(shift) > 0.053 || y.localContrast < x.localContrast * 0.84 || y.contrast < x.contrast * 0.81 {
            return "lost tonal separation"
        }
        if abs(intent.bias) >= 0.025 && (abs(shift) > 0.022 || shift * intent.bias < -0.002) {
            return "opposes capture compensation"
        }
        if let v = x.subjectBrightness, let next = y.subjectBrightness {
            if a.hasFace && (next < v - 0.012 || abs(next - v) > 0.043) { return "face brightness shift" }
            if abs(next - v) > 0.052 || y.subjectContrast < x.subjectContrast - 0.042 { return "subject separation" }
        }
        var lift = 0.0, dark = 0, chroma = 0.0
        var lightEdges = 0.0, retainedEdges = 0.0
        for i in grid.values.indices {
            let rgb = grid.colors[i]
            chroma += rgb.max() - rgb.min()
            if a.grid.values[i] < 0.12 {
                lift += grid.values[i] - a.grid.values[i]
                dark += 1
            }
            if i % LumaGrid.side > 0, a.grid.values[i] > 0.80, a.grid.values[i - 1] > 0.80 {
                lightEdges += abs(a.grid.values[i] - a.grid.values[i - 1])
                retainedEdges += abs(grid.values[i] - grid.values[i - 1])
            }
        }
        chroma /= Double(grid.values.count)
        if dark > 50 && lift / Double(dark) > 0.018 { return "deep shadow lift" }
        if lightEdges > 1 && retainedEdges < lightEdges * 0.76 { return "highlight detail loss" }
        if a.hasFace && abs(chroma - a.chroma) > 0.012 { return "portrait color change" }
        if goal == .vibrant && (chroma < a.chroma + 0.008 || chroma > a.chroma + 0.05) {
            return "color change outside bounds"
        }
        if goal == .mono && (chroma > 0.01 || y.localContrast < x.localContrast * 0.91) {
            return "weak monochrome edges"
        }
        if distance(a.grid, grid) < 0.009 { return "too close to original" }
        return nil
    }

    static func evaluate(
        _ source: CGImage, intent: PhotoIntent,
        model: (CGImage) -> AestheticSignal? = AestheticModel.score
    ) throws -> EditReport {
        try Task.checkCancellation()
        let base = try PhotoRenderer.resized(source, limit: 640)
        var grids: [LumaGrid] = []
        let correction = try EditAdvisor.evaluate(base, intent: intent, model: model) { grid in
            grids.append(grid)
        }
        #if os(iOS)
        let timing = CameraPerformance.Interval("Creative styles")
        defer { timing.end(.styles) }
        #endif
        let a = correction.original
        let candidates = candidates(a, intent: intent).map { plan in
            if plan.idea.goal == .mono, let seed = correction.tonalAlternative {
                return Candidate(idea: seed, fit: plan.fit)
            }
            return plan
        }
        var notes = correction.rejected.map { "\($0.goal.rawValue) — failed corrective gain or safety check" }
        var rejected = correction.rejected
        var ranked: [(Double, EditSuggestion, LumaGrid)] = []
        for candidate in candidates.sorted(by: { $0.fit > $1.fit }) {
            try Task.checkCancellation()
            let idea = candidate.idea
            try autoreleasepool {
                let preview = try PhotoRenderer.render(base, recipe: idea.recipe)
                guard let grid = LumaGrid(preview) else { return }
                if let reason = rejection(idea.goal, before: a, after: grid, intent: intent) {
                    notes.append("\(idea.goal.rawValue) — \(reason)")
                    rejected.append(idea)
                    return
                }
                // Two optional scores, using the same render that passed the pixel checks.
                try Task.checkCancellation()
                var merit = candidate.fit
                if ranked.count < 2, let original = a.photo.learned, let support = model(preview) {
                    merit += max(-0.04, min(0.04, (support.overall - original.overall) * 0.1))
                }
                ranked.append((merit, idea, grid))
            }
        }
        var merits = [Goal: Double]()
        var options = correction.options
        var recommended = correction.suggestions
        for (merit, idea, grid) in ranked.sorted(by: { $0.0 > $1.0 }) {
            if grids.contains(where: { distance($0, grid) < 0.014 }) {
                notes.append("\(idea.goal.rawValue) — too similar to a stronger option")
                rejected.append(idea)
                continue
            }
            if options.isEmpty && merit >= 0.69 && a.photo.verdict == .promising && a.photo.learned?.utility != true
                && abs(intent.bias) < 0.025
            {
                recommended = [idea]
            }
            merits[idea.goal] = merit
            options.append(idea)
            grids.append(grid)
        }
        if correction.evaluated == 0 {
            let reason: String
            if a.photo.verdict == .strong {
                reason = "strong original"
            } else if abs(intent.bias) >= 0.025 {
                reason = "deliberate compensation"
            } else if a.photo.learned?.utility == true {
                reason = "utility signal"
            } else if a.hasFace {
                reason = "insufficient face detail or shade evidence"
            } else {
                reason = "insufficient tonal, margin or horizon evidence"
            }
            notes.append("No corrective proposal — " + reason)
        }
        for idea in options { notes.append("\(idea.goal.rawValue) — \(idea.evidence)") }
        try Task.checkCancellation()
        return EditReport(
            original: a, suggestions: recommended, evaluated: candidates.count + correction.evaluated,
            options: options, reviewNotes: notes, rejected: rejected, merits: merits)
    }
}
