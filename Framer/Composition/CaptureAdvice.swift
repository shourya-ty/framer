import Foundation

// Values belong to one active camera configuration. Focus coordinates here
// are normalized in the visible, upright view, never sensor coordinates.
struct CaptureHardware: Sendable {
    var lensID = ""
    var bias: Float = 0
    var bounds: ClosedRange<Float> = 0...0
    var autoExposure = false
    var continuousFocusPoint: CGPoint?
    var adjusting = false
    var iso: Float?
    var seconds: Double?
    var flashPossible = false

    func limitedBias(_ requested: Float) -> Float? {
        guard requested.isFinite, bias.isFinite, bounds.lowerBound.isFinite, bounds.upperBound.isFinite,
            bounds.lowerBound < bounds.upperBound, bounds.contains(bias)
        else { return nil }
        return min(bounds.upperBound, max(bounds.lowerBound, requested))
    }

    func supports(_ adjustment: CaptureAdjustment) -> Bool {
        switch adjustment {
        case .bias(let value): return autoExposure && limitedBias(value) == value
        case .focus(let point): return continuousFocusPoint != nil && CGRect.frame.contains(point)
        }
    }
}

struct CaptureEvidence: Sendable {
    let metrics: SceneMetrics
    let subject: Placement?
    let strong: Bool
    let intention: ShotIdea?
    let brightTop: Double
    let upperDetail: Double
    let whiteBand: Double
    let lowerTone: Double
    let warmth: Double
    let clippedChannel: Double
    let nearWhite: Double
    let brightPatch: Double
    let faceCount: Int

    init(grid: LumaGrid, subjects: [Placement], strong: Bool, intention: ShotIdea? = nil, measured: SceneMetrics? = nil)
    {
        self.strong = strong
        self.intention = intention
        faceCount = subjects.filter { $0.kind == .face }.count
        let primary = subjects.first
        subject = primary
        metrics = measured ?? grid.measure(.frame, subject: primary?.box)
        var clipped = 0, shoulder = 0, channel = 0
        var foreground = 0.0, tint = 0.0
        let half = grid.values.count / 2
        for (i, tone) in grid.values.enumerated() {
            if i < half {
                if tone > 0.975 { clipped += 1 }
                if (0.80...0.965).contains(tone) { shoulder += 1 }
            } else {
                foreground += tone
            }
            if !grid.colors.isEmpty {
                let rgb = grid.colors[i]
                tint += rgb.x - rgb.z
                if rgb.max() > 0.985 { channel += 1 }
            }
        }
        brightTop = Double(clipped) / Double(half)
        upperDetail = Double(shoulder) / Double(half)
        // Count contiguous clipped columns descending from the upper edge.
        // This distinguishes a broad bright opening from scattered glints.
        var run = 0, widest = 0
        for x in 0..<LumaGrid.side {
            let filled = (0..<6).allSatisfy { grid.values[$0 * LumaGrid.side + x] > 0.965 }
            run = filled ? run + 1 : 0
            widest = max(widest, run)
        }
        whiteBand = Double(widest) / Double(LumaGrid.side)
        lowerTone = foreground / Double(half)
        warmth = tint / Double(grid.values.count)
        clippedChannel = Double(channel) / Double(grid.values.count)
        // Bright areas can sit below the top edge. Require several
        // neighboring samples in a patch, not just isolated specular points.
        var cells = [Int](repeating: 0, count: 32)
        var risky = 0
        for (i, tone) in grid.values.enumerated() {
            if tone > 0.90 { risky += 1 }
            if i < half && tone > 0.965 { cells[(i / 512) * 8 + (i % 64) / 8] += 1 }
        }
        nearWhite = Double(risky) / Double(grid.values.count)
        brightPatch = Double(cells.max() ?? 0) / 64
    }
}

enum CaptureAdjustment: Equatable, Sendable {
    case bias(Float)
    case focus(CGPoint)
}

struct CaptureProposal: Sendable {
    let adjustment: CaptureAdjustment
    let title: String
    let reason: String
    let tradeoff: String
    let evidence: CaptureEvidence
    let camera: CaptureHardware
    var supported: Bool { camera.supports(adjustment) }

    func stillApplies(to subjects: [Placement]) -> Bool {
        let faces = subjects.filter { $0.kind == .face }
        guard faces.count == evidence.faceCount else { return false }
        guard let subject = evidence.subject, subject.kind == .face else { return true }
        return faces.contains { $0.box.iou(subject.box) > 0.52 }
    }
    var action: String {
        switch adjustment {
        case .bias(let value): String(format: "Apply %+.1f EV", value)
        case .focus: "Focus"
        }
    }
}

enum CaptureDecision: Sendable {
    case wait
    case keep(String)
    case offer(CaptureProposal)
}

struct CaptureAdvisor {
    func assess(
        _ evidence: CaptureEvidence, camera: CaptureHardware,
        userFocused: Bool = false, subjectMoving: Bool = false
    ) -> CaptureDecision {
        guard !camera.adjusting, !subjectMoving else { return .wait }
        let m = evidence.metrics
        guard m.hasStructure else { return .keep("No clear adjustment needed.") }
        let portrait = evidence.subject?.kind == .face && evidence.faceCount == 1
        let deliberate = evidence.intention == .shadow || evidence.intention == .light
        let dim = m.brightness < 0.25 || (camera.seconds ?? 0) > 1.0 / 25 || (camera.iso ?? 0) > 1250
        let canChange =
            !camera.flashPossible && !evidence.strong && !deliberate && !dim
            && abs(camera.bias) < 0.025 && camera.autoExposure

        // Never try to fix both ends of the range by pushing a global control.
        if canChange, let p = evidence.subject, let tone = m.subjectBrightness,
            portrait, p.box.area > 0.018, (0.105...0.36).contains(tone),
            m.brightness - tone > 0.16, m.subjectEnergy > 0.018,
            m.highlights < 0.018, evidence.clippedChannel < 0.065, evidence.nearWhite < 0.10,
            let value = camera.limitedBias(tone < 0.30 && m.brightness - tone > 0.23 &&
                evidence.nearWhite < 0.035 ? 0.4 : 0.2), value >= 0.2
        {
            return .offer(
                CaptureProposal(
                    adjustment: .bias(value), title: "Brighten the face",
                    reason: "The face is much darker than its surroundings. A small lift may reveal more expression.",
                    tradeoff: "The whole photo gets brighter. Check the background for lost detail.",
                    evidence: evidence, camera: camera))
        }
        let clipped = (0.08...0.54).contains(evidence.brightTop)
            && (evidence.upperDetail > 0.045 || (0.10...0.58).contains(evidence.whiteBand))
        let patch = evidence.brightTop >= 0.032 && evidence.brightTop < 0.08
            && evidence.upperDetail > 0.09 && evidence.brightPatch >= 0.65 && m.shadows < 0.02
        if canChange, evidence.faceCount == 0, clipped || patch,
            (0.27...0.64).contains(evidence.lowerTone),
            m.shadows < 0.05, m.contrast > 0.16, (m.subjectBrightness ?? 0.5) > 0.28,
            let value = camera.limitedBias(patch ? -0.2 : evidence.brightTop > 0.22 ? -0.5 : -0.3), value <= -0.2
        {
            return .offer(
                CaptureProposal(
                    adjustment: .bias(value), title: "Protect bright detail",
                    reason:
                        "Parts of the upper view look nearly white. A slightly darker exposure may preserve more tone there.",
                    tradeoff: "The foreground will darken too. The processed photo may already retain this detail.",
                    evidence: evidence, camera: camera))
        }
        if !userFocused, !evidence.strong, !deliberate, portrait, let p = evidence.subject,
            p.box.area > 0.025, (m.subjectBrightness ?? 0) > 0.14, m.subjectEnergy > 0.018, p.box.margin > 0.035,
            p.confidence > 0.70,
            let point = camera.continuousFocusPoint,
            hypot(point.x - p.center.x, point.y - p.center.y) >
                (p.confidence > 0.88 && m.subjectEnergy < m.backgroundEdges * 0.40 && !dim ? 0.17 : 0.22),
            !p.box.contains(point), m.backgroundEdges > 0.095, m.subjectEnergy < m.backgroundEdges * 0.60,
            !dim || (p.confidence > 0.85 && m.subjectEnergy < m.backgroundEdges * 0.45)
        {
            return .offer(
                CaptureProposal(
                    adjustment: .focus(p.center), title: "Focus on the face",
                    reason:
                        "The focus point is away from the face and the background shows more detail. Give the face priority.",
                    tradeoff: "The background may soften. A smooth face alone cannot confirm missed focus.",
                    evidence: evidence, camera: camera))
        }
        if deliberate { return .keep("Keep the light and shadow contrast.") }
        if dim { return .keep("Keep the current exposure in low light.") }
        if abs(evidence.warmth) > 0.18 { return .keep("Keep the current color mood.") }
        return .keep("No adjustment needed.")
    }
}

// Track agreement across distinct observations. A stale, unsupported or
// changed suggestion disappears on the first disagreement.
struct CaptureAdviceFilter {
    private var previous: CaptureProposal?
    private var priorBox: CGRect?
    private(set) var offer: CaptureProposal?
    private(set) var explanation: String?
    private(set) var checking = false
    private(set) var subjectMoving = false

    mutating func update(_ evidence: CaptureEvidence, camera: CaptureHardware, userFocused: Bool) {
        let box = evidence.subject?.box
        subjectMoving = false
        if let a = priorBox, let b = box {
            subjectMoving = hypot(a.midX - b.midX, a.midY - b.midY) > 0.055 || a.iou(b) < 0.52
        }
        priorBox = box
        offer = nil
        explanation = nil
        checking = false
        let decision = CaptureAdvisor().assess(
            evidence, camera: camera, userFocused: userFocused, subjectMoving: subjectMoving)
        switch decision {
        case .wait: previous = nil; checking = true
        case .keep(let reason): previous = nil; explanation = reason
        case .offer(let next):
            defer { previous = next }
            guard next.supported, let prior = previous, prior.camera.lensID == camera.lensID,
                prior.camera.bias == camera.bias, prior.camera.bounds == camera.bounds,
                prior.title == next.title, abs(prior.evidence.metrics.brightness - evidence.metrics.brightness) < 0.075
            else { checking = true; return }
            switch (prior.adjustment, next.adjustment) {
            case (.focus(let a), .focus(let b)) where hypot(a.x - b.x, a.y - b.y) < 0.04:
                offer = next
            case (.bias(let a), .bias(let b)) where a == b:
                offer = next
            default: checking = true
            }
        }
    }
}
