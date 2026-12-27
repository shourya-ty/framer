import Foundation
import CoreGraphics

enum Technique: String, Sendable {
    case original = "As framed", centered = "Centered", thirds = "Thirds", symmetry = "Symmetry"
    case minimal = "Space", wide = "Wide", detail = "Detail", pattern = "Rhythm"

    var reason: String {
        switch self {
        case .original: "Keep this frame. Ready to capture."
        case .centered: "Bring the subject into the center."
        case .thirds: "Place the subject near a thirds crossing."
        case .symmetry: "Isolate the mirrored tones."
        case .minimal: "Give the subject a quieter surround."
        case .wide: "Emphasize the horizontal structure."
        case .detail: "Fill the frame with local contrast."
        case .pattern: "Isolate repeating edges."
        }
    }
}

struct Proposal: Sendable {
    let rect: CGRect
    let technique: Technique
    let fit: Double
    let metrics: SceneMetrics
    let subjects: [Placement]
    let merit: Double
}

struct Opportunity: Identifiable, Sendable {
    var id = UUID()
    let proposal: Proposal
    let preview: CGImage
    let assessment: PhotoAssessment
    let gain: Double
    var rect: CGRect { proposal.rect }
    var technique: Technique { proposal.technique }
}

struct Discovery: Sendable {
    let original: PhotoAssessment
    let choices: [Opportunity]
    let elapsed: Double
    let requests: Int
    let evaluated: Int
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
              min(rect.width * source.width, rect.height * source.height) >= 220 else { return false }
        for item in subjects {
            let fraction = item.box.intersection(rect).area / max(0.0001, item.box.area)
            if fraction > 0.015 && fraction < (item.kind == .face ? 0.995 : 0.96) { return false }
        }
        return true
    }

    func windows(grid: LumaGrid, subjects: [Placement], source: CGSize) -> [CGRect] {
        var result: [CGRect] = []
        let aspect = Double(source.width / source.height)
        let center = CGPoint(x: 0.5, y: 0.5)
        func add(_ point: CGPoint, _ size: CGSize, at anchor: CGPoint) {
            guard result.count < Self.maximumWindows else { return }
            let x = min(1 - size.width, max(0, point.x - anchor.x * size.width))
            let y = min(1 - size.height, max(0, point.y - anchor.y * size.height))
            let candidate = CGRect(origin: CGPoint(x: x, y: y), size: size)
            if valid(candidate, source: source, subjects: subjects),
               !result.contains(where: { $0.iou(candidate) > 0.94 }) { result.append(candidate) }
        }
        func size(_ ratio: Double, _ fraction: Double) -> CGSize {
            CGSize(width: min(1, ratio / aspect) * fraction, height: min(1, aspect / ratio) * fraction)
        }
        let structure = grid.measure(.frame)
        for point in [center, structure.centroid] {
            for ratio in [aspect, 1, 4.0 / 3, 1.5] {
                add(point, size(ratio, ratio == aspect ? 0.77 : 0.96), at: center)
            }
        }
        for p in subjects.prefix(3) {
            let span = min(0.91, max(0.58, max(p.box.width, p.box.height) * 1.65))
            add(p.center, size(aspect, span), at: center)
            add(p.center, size(1, 0.83), at: center)
            for x in [1.0 / 3, 2.0 / 3] {
                for y in [1.0 / 3, 2.0 / 3] {
                    add(p.center, size(aspect, max(0.78, span)), at: CGPoint(x: x, y: y))
                }
            }
        }
        for point in grid.detailCenters {
            add(point, size(aspect, 0.55), at: center)
            add(point, size(1, 0.7), at: center)
            add(point, size(1.5, 0.88), at: center)
        }
        // Shift the symmetry axis even when there is no detected subject.
        for point in [CGPoint(x: 0.3, y: 0.5), CGPoint(x: 0.7, y: 0.5),
                      CGPoint(x: 0.5, y: 0.3), CGPoint(x: 0.5, y: 0.7)] {
            add(point, size(aspect, 0.68), at: center)
        }
        return result
    }

    func proposal(_ rect: CGRect, grid: LumaGrid, subjects: [Placement], source: CGSize) -> Proposal {
        let inside = subjects.compactMap { p -> Placement? in
            let b = p.box.intersection(rect)
            guard b.area >= p.box.area * 0.96 else { return nil }
            let local = CGRect(x: (b.minX - rect.minX) / rect.width, y: (b.minY - rect.minY) / rect.height,
                               width: b.width / rect.width, height: b.height / rect.height)
            return CompositionScorer().measure(local, kind: p.kind, confidence: p.confidence)
        }
        let p = inside.first
        let m = grid.measure(rect, subject: p?.box)
        var fits: [(Technique, Double)] = []
        if let p, !p.nearBoundary {
            if p.centered { fits.append((.centered, 1 - hypot(p.center.x - 0.5, p.center.y - 0.5))) }
            if p.distance < 0.065 && inside.count <= 2 { fits.append((.thirds, p.alignment)) }
            if m.quietArea > 0.62 { fits.append((.minimal, m.quietArea)) }
        }
        if m.symmetry > 0.70 { fits.append((.symmetry, m.symmetry)) }
        if m.repetition > 0.68 { fits.append((.pattern, m.repetition)) }
        if rect.width * source.width > rect.height * source.height * 1.18 && m.horizontalEdges > 0.58 {
            fits.append((.wide, m.horizontalEdges))
        }
        let detail = min(1, m.localContrast / 0.19)
        if detail > 0.53 { fits.append((.detail, 0.78 * detail)) }
        let best = fits.max { $0.1 < $1.1 } ?? (.detail, 0)
        let risk = PhotoAssessment(metrics: m, subjects: inside, learned: nil).framingRisk
        var merit = 0.38 * best.1 + 0.23 * m.balance + 0.16 * min(1, m.contrast / 0.22)
        merit += 0.12 * detail - 0.16 * m.borderEnergy - 0.23 * risk
        merit -= 0.15 * (1 - rect.area)
        return Proposal(rect: rect, technique: best.0, fit: best.1, metrics: m, subjects: inside, merit: merit)
    }

    func shortlist(grid: LumaGrid, subjects: [Placement], source: CGSize, limit: Int) -> [Proposal] {
        let ranked = windows(grid: grid, subjects: subjects, source: source)
            .map { proposal($0, grid: grid, subjects: subjects, source: source) }
            .filter { $0.metrics.hasStructure && $0.fit > 0.42 && $0.subjects.first?.nearBoundary != true }
            .sorted { $0.merit > $1.merit }
        var selected: [Proposal] = []
        for item in ranked {
            if selected.count >= min(limit, Self.maximumCrops) { break }
            if selected.contains(where: { $0.rect.iou(item.rect) > overlapLimit ||
                ($0.technique == item.technique && $0.rect.iou(item.rect) > 0.36) }) { continue }
            selected.append(item)
        }
        return selected
    }

    func gain(_ item: Proposal, over baseline: Proposal, model: AestheticSignal?,
              original: PhotoAssessment) -> Double? {
        let delta: Double
        if let a = model, let b = original.learned {
            delta = max(-0.18, min(0.18, (a.overall - b.overall) * 0.36))
        } else { delta = 0 }
        let gain = item.merit - baseline.merit + delta
        let different = item.technique != baseline.technique && item.fit > 0.76 && item.rect.area < 0.75
        let richer = item.technique == .detail && item.metrics.localContrast > baseline.metrics.localContrast * 1.32
        if item.technique == .detail && !richer && delta < 0.10 { return nil }
        guard gain >= minimumGain || ((different || richer) && gain > -0.02 && delta > -0.07) else { return nil }
        if original.verdict == .strong {
            if !different && gain < 0.11 { return nil }
            // A mathematically tidier placement alone is a weak reason to
            // discard context from an already compelling frame.
            if (item.technique == .centered || item.technique == .thirds),
               delta < -0.045 || (item.rect.area < 0.50 && delta <= 0) { return nil }
        }
        return gain
    }

    func discover(image: CGImage, subjects: [Placement], source: CGSize, explore: Bool,
                  budget: Int, score: (CGImage) -> AestheticSignal?) -> Discovery? {
        let start = ProcessInfo.processInfo.systemUptime
        guard let grid = LumaGrid(image) else { return nil }
        let base = proposal(.frame, grid: grid, subjects: subjects, source: source)
        let signal = base.metrics.hasStructure || !base.subjects.isEmpty ? score(image) : nil
        let original = PhotoAssessment(metrics: base.metrics, subjects: base.subjects, learned: signal)
        var requests = signal == nil ? 0 : 1
        var choices: [Opportunity] = []
        var evaluated = 0
        if explore && base.metrics.hasStructure && !Task.isCancelled {
            let size = CGSize(width: image.width, height: image.height)
            for candidate in shortlist(grid: grid, subjects: subjects, source: source, limit: budget) {
                if Task.isCancelled { return nil }
                guard let crop = image.cropping(to: candidate.rect.pixels(in: size).integral) else { continue }
                // The request sees only these pixels. Never substitute a full-frame value.
                let learned = signal == nil ? nil : score(crop)
                if learned != nil { requests += 1 }
                evaluated += 1
                guard let gain = gain(candidate, over: base, model: learned, original: original) else { continue }
                let assessment = PhotoAssessment(metrics: candidate.metrics, subjects: candidate.subjects, learned: learned)
                choices.append(Opportunity(proposal: candidate, preview: crop, assessment: assessment, gain: gain))
            }
            if original.verdict == .strong {
                let frame = Proposal(rect: .frame, technique: .original, fit: 1, metrics: base.metrics,
                                     subjects: subjects, merit: base.merit)
                choices.append(Opportunity(proposal: frame, preview: image, assessment: original, gain: 0.10))
            }
        }
        choices.sort { $0.gain > $1.gain }
        var best: [Opportunity] = []
        for item in choices where best.count < 3 {
            if !best.contains(where: { $0.rect.iou(item.rect) > overlapLimit }) { best.append(item) }
        }
        return Discovery(original: original, choices: best, elapsed: ProcessInfo.processInfo.systemUptime - start,
                         requests: requests, evaluated: evaluated)
    }
}
