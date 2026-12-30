import Foundation
import CoreGraphics

// Captured at shutter time. No image, tracking patch or live coordinates
// cross into review. A pin can protect framing even if the user shot early.
struct PhotoIntent: Sendable {
    var guided = false
    var idea: ShotIdea?
    var bias = 0.0
}

struct EditEvidence: Sendable {
    let photo: PhotoAssessment
    let grid: LumaGrid
    let subjects: [Placement]
    let horizon: Horizon?
    let low: Double
    let high: Double
    let chroma: Double
    let cast: Double
    let saturated: Double
    let bright: Double
    var metrics: SceneMetrics { photo.metrics }
    var hasFace: Bool { subjects.contains { $0.kind == .face } }

    init(photo: PhotoAssessment, grid: LumaGrid, subjects: [Placement] = [], horizon: Horizon? = nil) {
        self.photo = photo
        self.grid = grid
        self.subjects = subjects
        self.horizon = horizon
        let sorted = grid.values.sorted()
        let count = Double(sorted.count)
        low = sorted[sorted.count / 20]
        high = sorted[sorted.count * 19 / 20]
        bright = Double(sorted.filter { $0 > 0.8 }.count) / count
        let average = grid.colors.reduce(.zero, +) / count
        cast = average.max() - average.min()
        chroma = grid.colors.reduce(0) { $0 + $1.max() - $1.min() } / count
        saturated = Double(grid.colors.filter { $0.max() > 0.993 }.count) / count
    }

    static func measure(_ image: CGImage, scene: SceneObservation?, model: (CGImage) -> AestheticSignal?) throws -> Self
    {
        try Task.checkCancellation()
        let layout = scene.map { CompositionAnalyzer().analyze($0, viewport: $0.imageSize) }
        let subjects = SubjectTracker.candidates(layout?.subjects ?? [])
        let size = CGSize(width: image.width, height: image.height)
        guard let grid = LumaGrid(image),
            let assessment = CandidateSearch().discover(
                image: image, subjects: subjects, source: size,
                explore: false, budget: 0, inputGrid: grid, score: model)?.original
        else { throw EditError.render }
        return Self(photo: assessment, grid: grid, subjects: subjects, horizon: layout?.horizon)
    }
}

struct EditSuggestion: Sendable, Identifiable {
    enum Goal: String, Sendable {
        case portrait = "Soft portrait", light = "Balanced light", definition = "Natural contrast"
        case mono = "Monochrome", trim = "Quieter edge", level = "Level horizon"
        case natural = "Natural", cinematic = "Cinematic", film = "Film", moody = "Moody", vibrant = "Vibrant"

        var corrective: Bool { [.portrait, .light, .definition, .trim, .level].contains(self) }
    }

    let goal: Goal
    let recipe: EditRecipe
    let effect: String
    let evidence: String
    let limitation: String
    var id: Goal { goal }
    var changesFrame: Bool { goal == .level || goal == .trim }
}

struct EditReport: Sendable {
    let original: EditEvidence
    var suggestions: [EditSuggestion]
    let evaluated: Int
    var options: [EditSuggestion] = []
    var reviewNotes: [String] = []
    var rejected: [EditSuggestion] = []
    var tonalAlternative: EditSuggestion?
    var merits: [EditSuggestion.Goal: Double] = [:]
    var recommendation: EditSuggestion? { suggestions.first }
    var keep: String { original.photo.verdict == .strong ? "Looks great as captured." : "Keep the original." }
}

enum EditAdvisor {
    static func proposals(_ input: EditEvidence, intent: PhotoIntent) -> [EditSuggestion] {
        let m = input.metrics
        let subject = input.photo.placement
        let strength = input.photo.strength?.technique
        let protected: [ShotIdea] = [.light, .shadow, .minimal, .contrast, .accent, .color]
        guard m.hasStructure, input.photo.verdict != .strong, input.photo.learned?.utility != true,
            (0.25...0.75).contains(m.brightness), m.contrast < 0.285, m.shadows < 0.105,
            m.highlights < 0.06, m.quietArea < 0.78, abs(intent.bias) < 0.025,
            !protected.contains(where: { $0 == intent.idea }),
            strength != .minimal, strength != .light, strength != .contrast,
            !(input.low < 0.055 && input.high > 0.9)
        else { return [] }

        var ideas: [EditSuggestion] = []
        if input.hasFace {
            // Keep scene color and exposure fixed. No blanket treatment of
            // faces, no lifting a featureless silhouette or guessing skin hue.
            if let subject, subject.kind == .face, subject.box.area > 0.018,
                let tone = m.subjectBrightness, (0.17...0.37).contains(tone),
                m.brightness - tone > 0.12, m.shadows < 0.04,
                m.subjectEnergy > 0.05
                    || (subject.confidence > 0.85 && m.subjectEnergy > 0.028
                        && m.brightness - tone > 0.20 && m.subjectContrast > 0.18)
            {
                var recipe = EditRecipe()
                recipe[.shadows] = min(24, (m.brightness - tone) * 95)
                if input.bright > 0.12 { recipe[.highlights] = -9 }
                ideas.append(
                    EditSuggestion(
                        goal: .portrait, recipe: recipe,
                        effect: "Open the shade on the face while keeping the light soft.",
                        evidence: "The face has visible detail in deeper shade than its surroundings.",
                        limitation: "Other dark areas will lighten too. Check the skin and background."))
            }
            return ideas
        }

        let neutral = input.cast < 0.11 && input.chroma < 0.24
        if input.bright - m.highlights > 0.065, input.bright < 0.42, input.low > 0.045, input.low < 0.27,
            input.high < 0.975, m.brightness < 0.64, input.cast < 0.22, input.chroma < 0.24
        {
            var recipe = EditRecipe()
            recipe[.highlights] = -min(26, 12 + input.bright * 42)
            recipe[.shadows] = min(16, 5 + (0.27 - input.low) * 55)
            ideas.append(
                EditSuggestion(
                    goal: .light, recipe: recipe,
                    effect: "Soften the brightest areas and reveal a little more in the shade.",
                    evidence:
                        "Bright tones cover \(Int(input.bright * 100))% of the frame and there’s detail below them.",
                    limitation: "Already clipped detail cannot be recovered. Check that the light still feels vivid."))
        }

        if m.contrast < 0.185, m.localContrast > 0.048, m.quietArea < 0.55,
            input.high - input.low < 0.65, input.high < 0.89, input.low > 0.07, neutral
        {
            var recipe = EditRecipe()
            recipe[.contrast] = min(31, 14 + (0.185 - m.contrast) * 165)
            if m.brightness < 0.39 && input.saturated < 0.005 {
                recipe[.exposure] = min(0.20, (0.43 - m.brightness) * 1.5)
            }
            ideas.append(
                EditSuggestion(
                    goal: .definition, recipe: recipe,
                    effect: "Give the detail more depth by separating light and dark tones.",
                    evidence: "There’s texture across the picture, but most of it sits in a narrow range of tones.",
                    limitation: "A softer original may better preserve haze or diffuse light."))
        }

        if !intent.guided, intent.idea == nil, input.subjects.allSatisfy({ $0.margin > 0.055 }),
            m.symmetry < 0.60, m.repetition < 0.65, input.photo.framingRisk == 0
        {
            if let trim = input.photo.suggestedTrim {
                var recipe = EditRecipe()
                recipe[.left] = trim.minX * 100
                recipe[.right] = (1 - trim.maxX) * 100
                recipe[.top] = trim.minY * 100
                recipe[.bottom] = (1 - trim.maxY) * 100
                ideas.append(
                    EditSuggestion(
                        goal: .trim, recipe: recipe,
                        effect: "Reduce the pull of a busy edge.", evidence: input.photo.explanation,
                        limitation: "This removes an eighth of the frame. Check the edges for important context."))
            } else if let tilt = input.horizon, tilt.confidence > 0.87,
                (1.4...3.5).contains(abs(tilt.clockwiseDegrees)), m.horizontalEdges > 0.62,
                m.localContrast > 0.035, strength == nil || strength?.placementOnly == true
            {
                var recipe = EditRecipe()
                recipe[.straighten] = tilt.clockwiseDegrees
                ideas.append(
                    EditSuggestion(
                        goal: .level, recipe: recipe,
                        effect: "Level the long edges that carry your eye across the frame.",
                        evidence: "Several horizontal edges support a small horizon correction.",
                        limitation: "Rotation trims all four edges. Keep the original if the angle was deliberate."))
            }
        }

        // Removing color is only offered as a second reading of an existing
        // tonal suggestion when shape, rather than hue, carries the picture.
        if !ideas.isEmpty, ideas.first?.changesFrame == false, !intent.guided, intent.idea == nil,
            (0.055...0.16).contains(input.chroma), input.cast < 0.075, m.localContrast > 0.075,
            !input.photo.observations.contains(where: {
                [.accent, .color].contains($0.technique) && $0.strength > 0.45
            })
        {
            var mono = ideas[0].recipe
            mono[.saturation] = -100
            mono[.contrast] = min(35, mono[.contrast] + max(6, (0.27 - m.contrast) * 110))
            ideas.append(
                EditSuggestion(
                    goal: .mono, recipe: mono,
                    effect: "Let the texture stand out in black and white.",
                    evidence: "Repeated light and dark edges are more prominent than the muted colors.",
                    limitation: "Different colors of similar brightness may merge."))
        }
        return Array(ideas.prefix(3))
    }

    // Compare rendered pixels with the original. Aesthetic support can
    // nudge the rank of a justified change, never supply its justification.
    static func value(_ proposal: EditSuggestion, before a: EditEvidence, after b: EditEvidence) -> Double? {
        let x = a.metrics, y = b.metrics
        let modelChange = (b.photo.learned?.overall ?? 0) - (a.photo.learned?.overall ?? 0)
        let paired = b.photo.learned != nil && a.photo.learned != nil
        guard y.highlights <= x.highlights + 0.003, y.shadows <= x.shadows + 0.006,
            b.saturated <= a.saturated + 0.015, abs(y.brightness - x.brightness) < 0.055,
            y.localContrast >= 0.86 * x.localContrast, b.photo.framingRisk <= a.photo.framingRisk,
            !paired || modelChange >= -0.12
        else { return nil }

        let gain: Double
        switch proposal.goal {
        case .portrait:
            guard let face = x.subjectBrightness, let next = y.subjectBrightness,
                next > face + 0.016, next - face < 0.07, abs(b.chroma - a.chroma) < 0.014
            else { return nil }
            gain = next - face
        case .light:
            guard b.low > a.low + 0.005, b.high < a.high - 0.003, y.contrast > 0.84 * x.contrast,
                abs(b.cast - a.cast) < 0.02
            else { return nil }
            gain = (b.low - a.low) + (a.high - b.high)
        case .definition:
            guard y.contrast > x.contrast + 0.007, y.contrast < x.contrast * 1.35,
                y.localContrast > x.localContrast, abs(b.chroma - a.chroma) < 0.025
            else { return nil }
            gain = y.contrast - x.contrast
        case .trim:
            guard x.borderEnergy - y.borderEnergy > 0.07, y.balance > x.balance + 0.07,
                b.subjects.count >= a.subjects.count
            else { return nil }
            gain = (y.balance - x.balance) * 0.25
        case .level:
            guard let corrected = b.horizon, abs(corrected.clockwiseDegrees) < 0.65,
                y.balance >= x.balance - 0.04, b.subjects.count >= a.subjects.count
            else { return nil }
            gain = 0.025
        case .natural, .cinematic, .film, .moody, .vibrant, .mono: return nil
        }
        return gain + (paired ? min(0.005, max(-0.005, modelChange * 0.04)) : 0)
    }

    static func evaluate(
        _ source: CGImage, intent: PhotoIntent,
        model: (CGImage) -> AestheticSignal? = AestheticModel.score
    ) throws -> EditReport {
        try evaluate(source, intent: intent, model: model, acceptedTone: { _ in })
    }

    static func evaluate(
        _ source: CGImage, intent: PhotoIntent, model: (CGImage) -> AestheticSignal?,
        acceptedTone: (LumaGrid) -> Void
    ) throws -> EditReport {
        try Task.checkCancellation()
        let image = try PhotoRenderer.resized(source, limit: 640)
        try Task.checkCancellation()
        let scene = try? VisionAnalyzer().analyze(image)
        let original = try EditEvidence.measure(image, scene: scene, model: model)
        let plans = proposals(original, intent: intent)
        let proposals = plans.filter { $0.goal.corrective }
        var rejected: [EditSuggestion] = []
        var results: [(EditSuggestion, Double)] = []
        for suggestion in proposals {
            try Task.checkCancellation()
            let preview = try PhotoRenderer.render(image, recipe: suggestion.recipe)
            try Task.checkCancellation()
            let next = suggestion.changesFrame ? try? VisionAnalyzer().analyze(preview) : scene
            if suggestion.changesFrame && (scene?.failures.isEmpty != true || next?.failures.isEmpty != true) {
                rejected.append(suggestion)
                continue
            }
            let edited = try EditEvidence.measure(
                preview, scene: next, model: original.photo.learned == nil ? { _ in nil } : model)
            if let gain = value(suggestion, before: original, after: edited) {
                if !suggestion.changesFrame { acceptedTone(edited.grid) }
                results.append((suggestion, gain))
            } else {
                rejected.append(suggestion)
            }
        }
        try Task.checkCancellation()
        let ranked = results.sorted { $0.1 > $1.1 }.map { $0.0 }
        let seed = ranked.first?.goal == plans.first?.goal ? plans.first { $0.goal == .mono } : nil
        return EditReport(
            original: original, suggestions: Array(ranked.prefix(1)), evaluated: proposals.count,
            options: ranked, rejected: rejected, tonalAlternative: seed)
    }
}
