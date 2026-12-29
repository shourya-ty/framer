import Foundation
import CoreGraphics

struct Proposal: Sendable {
    let rect: CGRect
    let technique: Technique
    let fit: Double
    let metrics: SceneMetrics
    let subjects: [Placement]
    let merit: Double
    var evidence: [TechniqueEvidence] = []
    var signature: [Double] = []
    var elements: [Int] = []
    var strategy: Technique = .original

    // A repeated detail can become the entire picture. Require the same
    // measured run to survive, with much greater prominence.
    func isolatesPattern(from base: Proposal) -> Bool {
        guard technique == .pattern, fit >= 0.80, rect.area < 0.55 else { return false }
        return base.evidence.contains { feature in
            guard feature.technique == .pattern, feature.evidence > 0.80,
                let run = feature.regions.first, run.area > 0.09, run.area < 0.36
            else { return false }
            return rect.contains(run) && run.area / rect.area > 0.40
        }
    }
}

struct Opportunity: Identifiable, Sendable {
    var id = UUID()
    let proposal: Proposal
    let preview: CGImage
    let assessment: PhotoAssessment
    let gain: Double
    var idea: ShotIdea?
    var palette: String?
    var intent: String { palette ?? idea?.rawValue ?? label }
    var rect: CGRect { proposal.rect }
    var technique: Technique { proposal.technique }
    var label: String {
        if technique == .detail && !proposal.subjects.isEmpty { return "Detail" }
        return technique.rawValue
    }
    var reason: String {
        if technique == .original {
            let prefix = assessment.strength.map { $0.technique.rawValue + " · " } ?? ""
            return prefix + assessment.explanation
        }
        if technique == .pattern { return "Fill the frame with the sequence of repeating edges." }
        if technique == .detail && !proposal.subjects.isEmpty {
            if rect.minY < 0.05 && rect.maxY < 0.88 {
                return "Trim the bottom to emphasize the detail above."
            }
            return "Bring out fine detail while keeping the subject in view."
        }
        return proposal.evidence.first { $0.technique == technique }?.reason ?? technique.reason
    }
}

struct Discovery: Sendable {
    let original: PhotoAssessment
    let choices: [Opportunity]
    let elapsed: Double
    let requests: Int
    let evaluated: Int
    var trace = SearchTrace()
    var captureEvidence: CaptureEvidence?
}

struct SearchTrace: Sendable {
    var windows = 0
    var featureMS = 0.0
    var rejected: [String] = []
    var shortlist: [String] = []
}

struct CandidateSearch {
    static let maximumWindows = 36
    static let maximumCrops = 4
    var minimumGain = 0.065
    var overlapLimit = 0.58

    // The short side must retain enough source samples. The source size
    // describes the observed frame, not the resolution of a future still.
    func valid(_ rect: CGRect, source: CGSize, subjects: [Placement]) -> Bool {
        guard !rect.isEmpty, CGRect.frame.contains(rect), rect.area >= 0.24,
            min(rect.width * source.width, rect.height * source.height) >= 220
        else { return false }
        for item in subjects {
            let fraction = item.box.intersection(rect).area / max(0.0001, item.box.area)
            if fraction > 0.015 && fraction < (item.kind == .face ? 0.995 : 0.96) { return false }
        }
        return true
    }

    struct Window {
        let rect: CGRect
        let strategy: Technique
    }

    func windows(grid: LumaGrid, subjects: [Placement], source: CGSize) -> [CGRect] {
        let regions = RegionalAnalysis(grid: grid, subjects: subjects, explore: true)
        let base = proposal(.frame, grid: grid, subjects: subjects, source: source, regions: regions)
        return windows(grid, subjects, source, regions, base).map(\.rect)
    }

    private func windows(
        _ grid: LumaGrid, _ subjects: [Placement], _ source: CGSize,
        _ regions: RegionalAnalysis, _ base: Proposal
    ) -> [Window] {
        let aspect = source.width / source.height
        let center = CGRect.frame.centerPoint
        // A broad edge-to-edge saliency box often describes the entire scene.
        // For an abstract study require independent structure inside that box.
        let protected = subjects.filter { $0.kind == .face || $0.box.area < 0.55 || !$0.nearBoundary }
        var groups: [Technique: [CGRect]] = [:]
        func add(_ strategy: Technique, _ point: CGPoint, _ w: Double, _ h: Double, at anchor: CGPoint? = nil) {
            let width = min(1, w), height = min(1, h)
            let x = min(1 - width, max(0, point.x - (anchor ?? center).x * width))
            let y = min(1 - height, max(0, point.y - (anchor ?? center).y * height))
            let rect = CGRect(x: x, y: y, width: width, height: height)
            let abstract = strategy.abstractStudy
            guard rect.area < 0.94, valid(rect, source: source, subjects: abstract ? protected : subjects) else {
                return
            }
            groups[strategy, default: []].append(rect)
        }
        for point in [center, base.metrics.centroid] {
            add(.original, point, 0.78, 0.78)
            for ratio in [1.0, 4.0 / 3, 1.5] {
                add(.wide, point, 0.94 * min(1, ratio / aspect), 0.94 * min(1, aspect / ratio))
            }
        }
        for rect in regions.axes {
            add(.symmetry, rect.centerPoint, rect.width, rect.height)
            add(.symmetry, rect.centerPoint, min(0.8, rect.width), min(0.8, rect.height))
        }
        for rect in regions.bands {
            if rect.area < 0.5 {
                add(.pattern, rect.centerPoint, max(0.56, rect.width + 0.12), max(0.56, rect.height + 0.12))
                add(.pattern, rect.centerPoint, max(0.58, rect.width + 0.20), max(0.58, rect.height + 0.18))
                add(.pattern, rect.centerPoint, max(0.70, rect.width + 0.30), max(0.70, rect.height + 0.30))
            }
            if rect.area >= 0.5 { add(.pattern, rect.centerPoint, rect.width, rect.height) }
            add(.pattern, rect.centerPoint, rect.width + 0.18, rect.height + 0.18)
        }
        for item in base.evidence
        where [.lines, .enclosure, .contrast, .color, .light, .accent, .surfaces].contains(item.technique) {
            let box = item.regions.reduce(CGRect.null) { $0.union($1) }
            for padding in [0.22, 0.40] {
                add(item.technique, box.centerPoint, max(0.58, box.width + padding), max(0.58, box.height + padding))
            }
        }
        // Local palettes and accents can be drowned out by the rest of a scene.
        for cell in regions.cells.sorted(by: {
            abs($0.tone - base.metrics.brightness) > abs($1.tone - base.metrics.brightness)
        }).prefix(3)
        where abs(cell.tone - base.metrics.brightness) > 0.27 {
            add(.light, cell.box.centerPoint, 0.68, 0.68)
        }
        for cell in regions.cells.sorted(by: { $0.chroma > $1.chroma }).prefix(4) where cell.chroma > 0.38 {
            add(.accent, cell.box.centerPoint, 0.66, 0.66)
        }
        for row in 0..<8 {
            for col in 0..<8 {
                let i = row * 8 + col
                let cell = regions.cells[i]
                guard cell.texture < 0.025 else { continue }
                for j in [col < 7 ? i + 1 : i, row < 7 ? i + 8 : i] where regions.cells[j].texture > 0.13 {
                    add(.surfaces, cell.box.union(regions.cells[j].box).centerPoint, 0.68, 0.68)
                }
            }
        }
        let colors = regions.cells.filter { $0.hue != nil }
        for cell in colors.prefix(12) {
            if let other = colors.first(where: {
                let d = abs(($0.hue ?? 0) - (cell.hue ?? 0))
                let span = hypot($0.box.midX - cell.box.midX, $0.box.midY - cell.box.midY)
                return (3...9).contains(d) && (0.25...0.58).contains(span)
            }) {
                let mid = cell.box.union(other.box).centerPoint
                add(.color, mid, 0.76, 0.76)
                add(.color, mid, 0.62, 0.62)
            }
        }
        for point in grid.detailCenters {
            add(.detail, point, 0.56, 0.56)
            add(.detail, point, 0.78, 0.78)
        }
        for p in subjects.prefix(3) {
            let span = min(0.91, max(0.62, max(p.box.width, p.box.height) * 1.65))
            add(.centered, p.center, span, span)
            add(.centered, p.center, 0.86 * min(1, 1 / aspect), 0.86 * min(1, aspect))
            add(.thirds, p.center, 0.81, 0.81, at: p.nearestThird)
            add(.golden, p.center, 0.86, 0.86, at: p.nearestGolden)
            if p.box.area < 0.24, base.metrics.quietArea > 0.40 {
                let quiet = regions.cells.filter { $0.texture < 0.035 && !$0.box.intersects(p.box) }
                if let far = quiet.max(by: { $0.box.union(p.box).area < $1.box.union(p.box).area }) {
                    add(.minimal, far.box.union(p.box).centerPoint, 0.91, 0.91)
                    add(.minimal, p.center, 0.88, 0.88, at: p.center)
                }
            }
        }

        // Round robin, independent of how many seeds a detector produces.
        let order: [Technique] = [
            .lines, .enclosure, .pattern, .symmetry, .contrast, .color, .light, .minimal, .accent, .surfaces,
            .detail, .original, .wide, .centered, .golden, .thirds,
        ]
        var result: [Window] = []
        for round in 0..<(groups.values.map(\.count).max() ?? 0) {
            for strategy in order {
                guard let options = groups[strategy], round < options.count else { continue }
                let rect = options[round]
                if result.contains(where: { $0.rect.iou(rect) > 0.91 }) { continue }
                result.append(Window(rect: rect, strategy: strategy))
                if result.count == Self.maximumWindows { return result }
            }
        }
        return result
    }

    func proposal(
        _ rect: CGRect, grid: LumaGrid, subjects: [Placement], source: CGSize,
        regions: RegionalAnalysis? = nil, strategy: Technique = .original
    ) -> Proposal {
        var elements: [Int] = []
        let inside = subjects.enumerated().compactMap { i, p -> Placement? in
            let b = p.box.intersection(rect)
            guard b.area >= p.box.area * 0.96 else { return nil }
            elements.append(i)
            return CompositionScorer().measure(b.relative(to: rect), kind: p.kind, confidence: p.confidence)
        }
        let m = grid.measure(rect, subject: inside.first?.box)
        let aspect = rect.width * source.width / (rect.height * source.height)
        var evidence = TechniqueEvidence.observations(m, subjects: inside, aspect: aspect)
        if let regions { evidence += regions.observations(in: rect) }
        // Let a specific relationship take precedence over generic texture.
        if evidence.contains(where: { $0.technique != .detail && $0.strength >= 0.55 }) {
            evidence.removeAll { $0.technique == .detail }
        }
        let best = evidence.max { $0.strength < $1.strength }
        let fit = best?.strength ?? 0
        let risk = PhotoAssessment(metrics: m, subjects: inside, learned: nil, evidence: evidence).framingRisk
        let detail = min(1, m.localContrast / 0.19)
        var merit = 0.33 * fit + 0.23 * m.balance + 0.16 * min(1, m.contrast / 0.22)
        merit += 0.12 * detail - 0.16 * m.borderEnergy - 0.23 * risk
        merit -= 0.16 * (1 - rect.area)
        if rect.area < 0.44 { merit -= 0.07 }
        return Proposal(
            rect: rect, technique: best?.technique ?? .original, fit: fit, metrics: m, subjects: inside,
            merit: merit, evidence: evidence, signature: grid.patch(rect, side: 10),
            elements: elements, strategy: strategy)
    }

    func similar(_ a: Proposal, _ b: Proposal) -> Bool {
        let overlap = a.rect.iou(b.rect)
        if overlap > overlapLimit || (a.technique == b.technique && overlap > 0.36) { return true }
        if !a.elements.isEmpty && a.elements == b.elements
            && (overlap > 0.31 || (a.technique.placementOnly && b.technique.placementOnly))
        {
            return true
        }
        guard !a.signature.isEmpty, a.signature.count == b.signature.count else { return false }
        let difference = zip(a.signature, b.signature).reduce(0.0) { $0 + abs($1.0 - $1.1) }
        return difference / Double(a.signature.count) < 0.045
    }

    func shortlist(grid: LumaGrid, subjects: [Placement], source: CGSize, limit: Int) -> [Proposal] {
        let regions = RegionalAnalysis(grid: grid, subjects: subjects, explore: true)
        let base = proposal(.frame, grid: grid, subjects: subjects, source: source, regions: regions)
        var trace = SearchTrace()
        return shortlist(grid, subjects, source, limit, regions, base, &trace)
    }

    private func shortlist(
        _ grid: LumaGrid, _ subjects: [Placement], _ source: CGSize, _ limit: Int,
        _ regions: RegionalAnalysis, _ base: Proposal, _ trace: inout SearchTrace
    ) -> [Proposal] {
        guard limit > 0 else { return [] }
        let windows = windows(grid, subjects, source, regions, base)
        let remaining = Self.maximumWindows - trace.windows
        trace.windows += min(remaining, windows.count)
        var ranked: [Proposal] = []
        for window in windows.prefix(remaining) {
            if Task.isCancelled { return [] }
            let item = proposal(
                window.rect, grid: grid, subjects: subjects, source: source, regions: regions, strategy: window.strategy
            )
            guard item.metrics.hasStructure && item.fit > 0.42 && item.subjects.first?.nearBoundary != true else {
                trace.rejected.append(window.strategy.rawValue + " · weak or clipped")
                continue
            }
            if !valid(item.rect, source: source, subjects: subjects)
                && (item.fit < 0.72 || !item.technique.abstractStudy)
            {
                trace.rejected.append(item.technique.rawValue + " · insufficient structure inside region")
                continue
            }
            if losesContext(item, base) {
                trace.rejected.append(item.technique.rawValue + " · lost context")
                continue
            }
            ranked.append(item)
        }
        // A context-preserving near-copy would otherwise eliminate a
        // concentrated study of the same run before the model sees it.
        func priority(_ item: Proposal) -> Double {
            item.merit + (item.isolatesPattern(from: base) ? 0.11 : 0)
        }
        ranked.sort { priority($0) > priority($1) }
        var selected: [Proposal] = []
        for unique in [true, false] {
            for item in ranked {
                if selected.count >= min(limit, Self.maximumCrops) { return selected }
                if unique
                    && selected.contains(where: {
                        $0.technique == item.technique || ($0.technique.placementOnly && item.technique.placementOnly)
                    })
                {
                    continue
                }
                if selected.contains(where: { similar($0, item) }) {
                    if unique { trace.rejected.append(item.technique.rawValue + " · similar") }
                    continue
                }
                selected.append(item)
            }
        }
        return selected
    }

    func losesContext(_ item: Proposal, _ base: Proposal) -> Bool {
        for feature in base.evidence where feature.strength > 0.68 {
            switch feature.technique {
            case .minimal:
                if item.rect.area < 0.68 || item.subjects.isEmpty { return true }
            case .enclosure, .lines:
                if !feature.regions.allSatisfy(item.rect.contains) { return true }
            case .contrast, .color, .accent:
                if !feature.regions.allSatisfy({ item.rect.contains($0.centerPoint) }) { return true }
            default: break
            }
        }
        return false
    }

    func gain(
        _ item: Proposal, over baseline: Proposal, model: AestheticSignal?,
        original: PhotoAssessment
    ) -> Double? {
        let delta: Double
        if let a = model, let b = original.learned {
            delta = max(-0.18, min(0.18, (a.overall - b.overall) * 0.36))
        } else {
            delta = 0
        }
        if item.rect.area < 0.50 && delta < -0.04 { return nil }
        if item.isolatesPattern(from: baseline), delta > -0.035, model != nil, original.learned != nil,
            item.metrics.balance >= 0.72
        {
            return 0.07 + delta
        }
        if !item.elements.contains(0), let subject = baseline.subjects.first, subject.box.area > 0.55,
            subject.box.intersects(item.rect), delta < 0.025
        {
            return nil
        }
        let gain = item.merit - baseline.merit + delta
        let prior = baseline.evidence.filter { $0.technique == item.technique }.map(\.strength).max() ?? 0
        let different =
            item.technique != baseline.technique && item.fit > 0.76 && item.rect.area < 0.75 && item.fit - prior > 0.13
            && !item.technique.placementOnly
        if item.technique.placementOnly {
            guard
                delta >= 0.025
                    || (original.verdict != .strong && item.rect.area >= 0.55
                        && item.metrics.balance - baseline.metrics.balance > 0.12 && delta >= 0)
            else { return nil }
        }
        let richer = item.technique == .detail && item.metrics.localContrast > baseline.metrics.localContrast * 1.32
        if item.technique == .detail && !richer && delta < 0.10 { return nil }
        guard gain >= minimumGain || ((different || richer) && gain > -0.02 && delta > -0.07) else { return nil }
        if original.verdict == .strong {
            if !different && gain < 0.11 { return nil }
            // A mathematically tidier placement alone is a weak reason to
            // discard context from an already compelling frame.
            if item.technique.placementOnly,
                delta < -0.045 || (item.rect.area < 0.50 && delta <= 0)
            {
                return nil
            }
        }
        return gain
    }

    func discover(
        image: CGImage, subjects: [Placement], source: CGSize, explore: Bool,
        budget: Int, optics: GuideOptics? = nil, inputGrid: LumaGrid? = nil, score: (CGImage) -> AestheticSignal?
    ) -> Discovery? {
        let start = ProcessInfo.processInfo.systemUptime
        guard let grid = inputGrid ?? LumaGrid(image) else { return nil }
        var trace = SearchTrace()
        guard !Task.isCancelled else { return nil }
        // Avoid structural searches and model inference on empty views.
        if subjects.isEmpty, let low = grid.values.min(), let high = grid.values.max(), high - low < 0.09 {
            let flat = PhotoAssessment(metrics: grid.measure(.frame), subjects: [], learned: nil)
            return Discovery(
                original: flat, choices: [], elapsed: ProcessInfo.processInfo.systemUptime - start, requests: 0,
                evaluated: 0)
        }
        let regions = RegionalAnalysis(grid: grid, subjects: subjects, explore: explore)
        let base = proposal(.frame, grid: grid, subjects: subjects, source: source, regions: regions)
        trace.featureMS = (ProcessInfo.processInfo.systemUptime - start) * 1000
        let signal = base.metrics.hasStructure || !base.subjects.isEmpty ? score(image) : nil
        var original = PhotoAssessment(
            metrics: base.metrics, subjects: base.subjects, learned: signal, evidence: base.evidence)
        if original.verdict == .promising, original.strength == nil, original.action == nil,
            base.metrics.borderEnergy > 0.36, let (edge, trim) = regions.busiestBorder,
            subjects.allSatisfy({ $0.box.relative(to: trim).margin >= 0.05 })
        {
            original.considerTrim(trim, edge: edge, alternative: grid.measure(trim))
            trace.windows += 1
        }
        if let optics {
            return GuidePlanner(optics: optics).plan(
                image: image, grid: grid, source: source, regions: regions, base: base, original: original,
                budget: budget, started: start, trace: trace, score: score)
        }
        var requests = signal == nil ? 0 : 1
        var choices: [Opportunity] = []
        var evaluated = 0
        if explore && base.metrics.hasStructure && !Task.isCancelled {
            let size = CGSize(width: image.width, height: image.height)
            for candidate in shortlist(grid, subjects, source, budget, regions, base, &trace) {
                if Task.isCancelled { return nil }
                guard let crop = image.cropping(to: candidate.rect.pixels(in: size).integral) else { continue }
                // The request sees only these pixels. Never substitute a full-frame value.
                let learned = signal == nil ? nil : score(crop)
                if learned != nil { requests += 1 }
                evaluated += 1
                let tag = candidate.technique.rawValue
                let model = learned.map { String(format: "%+.2f", $0.overall) } ?? "rules"
                trace.shortlist.append(
                    String(
                        format: "%@ → %@ %.2f · %@ · %.0f%% area",
                        candidate.strategy.rawValue, tag, candidate.fit, model, candidate.rect.area * 100))
                guard let gain = gain(candidate, over: base, model: learned, original: original) else {
                    trace.rejected.append(tag + " · insufficient gain")
                    continue
                }
                let assessment = PhotoAssessment(
                    metrics: candidate.metrics, subjects: candidate.subjects, learned: learned,
                    evidence: candidate.evidence)
                choices.append(Opportunity(proposal: candidate, preview: crop, assessment: assessment, gain: gain))
            }
            if original.verdict == .strong || ((original.strength?.strength ?? 0) > 0.72 && original.action == nil) {
                let frame = Proposal(
                    rect: .frame, technique: .original, fit: 1, metrics: base.metrics,
                    subjects: subjects, merit: base.merit, evidence: base.evidence, signature: base.signature,
                    elements: base.elements)
                choices.append(
                    Opportunity(
                        proposal: frame, preview: image, assessment: original,
                        gain: original.verdict == .strong ? 0.10 : 0.045))
            }
        }
        choices.sort { $0.gain > $1.gain }
        var best: [Opportunity] = []
        for item in choices where best.count < 3 {
            if best.contains(where: { similar($0.proposal, item.proposal) }) {
                trace.rejected.append(item.technique.rawValue + " · similar final")
            } else {
                best.append(item)
            }
        }
        return Discovery(
            original: original, choices: best, elapsed: ProcessInfo.processInfo.systemUptime - start,
            requests: requests, evaluated: evaluated, trace: trace)
    }
}
