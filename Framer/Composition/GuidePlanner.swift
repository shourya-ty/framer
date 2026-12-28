import Foundation
import CoreGraphics

// All factors here are hardware factors. Only CameraView converts them for display.
struct GuideOptics: Sendable {
    let zoom: Double
    let bounds: ClosedRange<Double>
    let presets: [Double]
    static let preview = GuideOptics(zoom: 1, bounds: 1...2, presets: [1, 2])

    func supports(_ span: Double) -> Bool {
        guard span > 0, span <= 1, zoom > 0, bounds.contains(zoom / span) else { return false }
        if span == 1 { return true }
        let native = presets.filter { $0 <= zoom / span }.max() ?? bounds.lowerBound
        return span >= 0.50 && zoom / span <= native * 1.65
    }
}

enum ShotIdea: String, Sendable {
    case portrait = "A closer portrait"
    case environment = "A portrait in its setting"
    case group = "Keep everyone together"
    case light = "A pool of light"
    case shadow = "A dark shape against light"
    case color = "Two colors in contrast"
    case accent = "A splash of color"
    case backdrop = "Light above the detail"
    case surfaces = "Texture beside quiet space"
    case contrast = "Two contrasting shapes"
    case lines = "Lines drawing together"
    case enclosure = "A frame within the scene"
    case pattern = "A repeating rhythm"
    case wide = "Layers across the scene"
    case symmetry = "Matching shapes"
    case minimal = "Space around the subject"
    case detail = "Texture up close"
}

// A plan starts with a relationship to preserve. Solve for a camera view
// containing that relationship, then check its pixels and its reachability.
// No dependence on the live matcher state or on the previous winner.
struct GuidePlanner {
    let optics: GuideOptics

    private struct Plan {
        let idea: ShotIdea
        let strategy: Technique
        let frame: CGRect
        let support: Double
    }

    // Equal fractions of both axes preserve the actual viewfinder aspect.
    private func framing(_ box: CGRect, margin: Double, minimum: Double, lower: Double = 0) -> CGRect {
        let span = max(minimum, max(box.width, box.height) / (1 - 2 * margin))
        guard span < 0.88 else { return .frame }
        let x = min(1 - span, max(0, box.midX - span / 2))
        let y = min(1 - span, max(0, box.midY - span * (0.5 - lower)))
        return CGRect(x: x, y: y, width: span, height: span)
    }

    private func plans(_ regions: RegionalAnalysis, base: Proposal) -> [Plan] {
        var result: [Plan] = []
        func add(_ idea: ShotIdea, _ strategy: Technique, _ frame: CGRect, _ support: Double) {
            result.append(Plan(idea: idea, strategy: strategy, frame: frame, support: min(1, support)))
        }

        let faces = base.subjects.filter { $0.kind == .face }
        if !faces.isEmpty {
            let box = faces.reduce(CGRect.null) { $0.union($1.box) }
            // Reserve space below the faces and keep a group intact.
            guard box.margin > 0.038, box.area > 0.006 else { return [] }
            let idea: ShotIdea = faces.count == 1 ? .portrait : .group
            let close = framing(box, margin: faces.count > 1 ? 0.14 : 0.31, minimum: 0.64, lower: 0.13)
            if close != .frame { add(idea, .centered, close, 0.92) }
            add(faces.count == 1 ? .environment : idea, .wide, .frame, 0.81)
            return result
        }

        // The same structure can be the whole photograph or become an
        // isolated detail. Preserve its endpoints in either interpretation.
        let layered = regions.layered || base.evidence.contains { $0.technique == .wide }
        for feature in base.evidence where feature.strength >= 0.58 {
            let box = feature.regions.reduce(CGRect.null) { $0.union($1) }
            let idea: ShotIdea
            switch feature.technique {
            case .color: idea = .color
            case .contrast: idea = .contrast
            case .pattern: idea = .pattern
            case .accent: idea = .accent
            case .minimal: idea = .minimal
            case .symmetry: idea = .symmetry
            case .surfaces: idea = .surfaces
            case .enclosure: idea = .enclosure
            case .lines: idea = .lines
            case .wide: idea = .wide
            default: continue
            }
            if feature.strength > 0.66 {
                add(idea, feature.technique, .frame, feature.strength)
            }
            guard !box.isNull, idea != .minimal, idea != .wide,
                !(layered && idea == .color)
            else { continue }
            let close = framing(box, margin: idea == .pattern ? 0.035 : 0.13, minimum: 0.64)
            if close != .frame { add(idea, feature.technique, close, feature.evidence) }
        }

        // Seek a local subject even if Vision returned the entire scene or
        // nothing. A connected core must contrast with its immediate surround.
        if let quiet = regions.litBackdrop {
            add(.backdrop, .light, quiet, 0.93)
        }
        for motif in regions.motifs {
            if base.metrics.symmetry > 0.70 || (motif.idea == .detail && base.metrics.repetition > 0.70) { continue }
            let view = framing(motif.box, margin: 0.19, minimum: 0.63)
            let box = motif.box.relative(to: view)
            guard box.margin >= 0.055, box.area >= 0.045 else { continue }
            // A second element beside the accent can be essential to
            // the picture. Include both instead of bisecting a neighbor.
            let context = base.subjects.filter { $0.margin > 0.025 && $0.box.area < 0.28 }
                .reduce(motif.box) { $0.union($1.box) }
            let complete = framing(context, margin: 0.075, minimum: view.width)
            if complete != .frame && motif.box.relative(to: complete).margin > 0.05 {
                add(motif.idea, motif.strategy, complete, motif.support)
            }
            if motif.idea != .detail && motif.box.margin > 0.10 && motif.box.area > 0.055 && base.fit < 0.68 {
                add(motif.idea, motif.strategy, .frame, motif.support * 0.86)
            }
        }
        // Recover local axes and runs that are lost in the entire scene.
        for axis in regions.axes.prefix(3) {
            let view = framing(axis, margin: 0, minimum: 0.64)
            if view != .frame { add(.symmetry, .symmetry, view, 0.78) }
        }
        for run in regions.bands.prefix(3) {
            let view = framing(run, margin: 0.03, minimum: 0.64)
            if view != .frame { add(.pattern, .pattern, view, 0.82) }
        }
        if regions.layered && base.metrics.horizontalEdges > 0.53 && base.metrics.quietArea > 0.24 {
            add(.wide, .wide, .frame, 0.79)
        }
        return result
    }

    // Never cut into a face. Preserve distinct objects, but don't mistake
    // broad edge-touching saliency (often the whole facade) for a person.
    func preserves(_ frame: CGRect, subjects: [Placement], pattern: Bool = false) -> Bool {
        for p in subjects {
            let box = p.box.relative(to: frame)
            if p.kind == .face {
                if box.margin < 0.038 || box.height > 0.62 { return false }
            } else if frame != .frame {
                if pattern && p.box.area > 0.55 && p.margin < 0.015 { continue }
                let fraction = frame.intersection(p.box).area / max(0.0001, p.box.area)
                if p.box.area > 0.018 && (p.margin > 0.02 || p.box.area > 0.20) && fraction < 0.97 { return false }
                if fraction > 0.04 && fraction < 0.94 { return false }
            }
        }
        return true
    }

    func plan(
        image: CGImage, grid: LumaGrid, source: CGSize, regions: RegionalAnalysis, base: Proposal,
        original: PhotoAssessment, budget: Int, started: Double, trace initial: SearchTrace,
        score: (CGImage) -> AestheticSignal?
    ) -> Discovery? {
        var trace = initial
        let search = CandidateSearch()
        let size = CGSize(width: image.width, height: image.height)
        var ranked: [(Plan, Proposal, Double)] = []
        for plan in plans(regions, base: base).prefix(CandidateSearch.maximumWindows) {
            if Task.isCancelled { return nil }
            trace.windows += 1
            let frame = plan.frame
            let name = plan.idea.rawValue
            guard optics.supports(frame.width),
                frame == .frame || min(source.width, source.height) * frame.width >= 220,
                preserves(frame, subjects: base.subjects, pattern: plan.idea == .pattern)
            else {
                trace.rejected.append(name + " · reach or subject margin")
                continue
            }
            var p =
                frame == .frame
                ? base
                : search.proposal(
                    frame, grid: grid, subjects: base.subjects, source: source, regions: regions,
                    strategy: plan.strategy)
            p.strategy = plan.strategy
            let m = p.metrics
            guard m.hasStructure, m.balance > 0.54, m.contrast > 0.075,
                m.shadows + m.highlights < 0.58, m.borderEnergy < 0.48
            else {
                trace.rejected.append(name + " · weak structure or busy edge")
                continue
            }
            if [.symmetry, .pattern, .color, .contrast, .enclosure, .lines].contains(plan.strategy),
                !p.evidence.contains(where: { $0.technique == plan.strategy && $0.strength > 0.55 })
            {
                trace.rejected.append(name + " · lost relationship")
                continue
            }
            if plan.idea == .backdrop && m.quietArea < 0.28 {
                trace.rejected.append(name + " · weak separation")
                continue
            }
            if frame != .frame && plan.idea == .color {
                // Preserve both swatches. Enlarging two tiny cores at the
                // expense of the surrounding colors can break the pairing.
                let coverage = p.evidence.first { $0.technique == .color }?.strength ?? 0
                let original = base.evidence.first { $0.technique == .color }?.strength ?? 0
                if coverage < original {
                    trace.rejected.append(name + " · weakened color pair")
                    continue
                }
            }
            let distraction = max(0, m.borderEnergy - base.metrics.borderEnergy)
            let integrity = 0.17 * m.balance + 0.10 * min(1, m.contrast / 0.19) - 0.40 * distraction
            let priority = plan.support * 0.64 + integrity + (frame == .frame ? 0 : 0.065)
            ranked.append((plan, p, priority))
        }

        var evaluated = 0
        var requests = original.learned == nil ? 0 : 1
        var choices: [Opportunity] = []
        var tried: [CGRect] = []
        for (plan, p, priority) in ranked.sorted(by: { $0.2 > $1.2 }) {
            if Task.isCancelled { return nil }
            guard !tried.contains(where: { $0.iou(p.rect) > 0.77 }) else { continue }
            tried.append(p.rect)
            let pixels: CGImage
            let assessment: PhotoAssessment
            if p.rect == .frame {
                pixels = image
                assessment = original
            } else {
                guard evaluated < min(CandidateSearch.maximumCrops, budget),
                    let crop = image.cropping(to: p.rect.pixels(in: size).integral)
                else { continue }
                pixels = crop
                evaluated += 1
                let signal = original.learned == nil ? nil : score(crop)
                if signal != nil { requests += 1 }
                assessment = PhotoAssessment(
                    metrics: p.metrics, subjects: p.subjects, learned: signal, evidence: p.evidence)
            }
            let model = assessment.learned?.overall ?? 0
            let rank = priority + 0.12 * model
            trace.shortlist.append(String(format: "%@ %.2f · %.0f%% area", plan.idea.rawValue, rank, 100 * p.rect.area))
            let splitsObject =
                plan.idea == .pattern && p.rect != .frame
                && base.subjects.contains {
                    $0.box.intersection(p.rect).area < 0.90 * $0.box.area
                }
            if splitsObject, assessment.learned != nil, let originalScore = original.learned?.overall,
                model < originalScore - 0.25
            {
                trace.rejected.append(plan.idea.rawValue + " · pattern loses too much context")
                continue
            }
            // A different interpretation needn't win a score comparison.
            // Reject weak support and severe damage to a good original.
            guard rank > 0.72, model > -0.40,
                assessment.learned == nil || model > (original.learned?.overall ?? 0) - 0.63,
                !(assessment.learned?.utility == true && model < 0.18),
                assessment.verdict != .improve
            else {
                trace.rejected.append(plan.idea.rawValue + " · weak result")
                continue
            }
            let item = Opportunity(
                proposal: p, preview: pixels, assessment: assessment, gain: rank,
                idea: plan.idea, palette: plan.idea == .color ? regions.colorPair(p) : nil)
            guard let target = FramingTarget(item, zoom: optics.zoom),
                target.match(grid, zoom: optics.zoom, faces: base.subjects.filter { $0.kind == .face }.map(\.box)).cue
                    != .lost
            else {
                trace.rejected.append(plan.idea.rawValue + " · ambiguous reference")
                continue
            }
            choices.append(item)
        }
        return Discovery(
            original: original, choices: choices.sorted { $0.gain > $1.gain },
            elapsed: ProcessInfo.processInfo.systemUptime - started,
            requests: requests, evaluated: evaluated, trace: trace)
    }
}
