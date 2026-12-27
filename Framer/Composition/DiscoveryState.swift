import Foundation

struct AssessmentBudget {
    var baseInterval = 1.0
    private(set) var cost = 0.0
    var interval: Double { max(baseInterval, min(4, 2.5 * cost)) }
    var crops: Int { cost > 0.55 ? 1 : cost > 0.28 ? 2 : CandidateSearch.maximumCrops }

    mutating func completed(in seconds: Double) {
        cost = cost == 0 ? seconds : 0.65 * cost + 0.35 * seconds
    }
}

struct OpportunityFilter {
    private var previous: [Opportunity] = []
    private(set) var choices: [Opportunity] = []
    private var challenger: UUID?
    private var tick = 0

    mutating func update(_ next: [Opportunity]) {
        tick += 1
        var matched: [Opportunity] = []
        for var choice in next.prefix(3) {
            let eligible = previous.filter { prior in
                prior.technique == choice.technique && !matched.contains { $0.id == prior.id }
            }
            if let prior = eligible
                .max(by: { $0.rect.iou(choice.rect) < $1.rect.iou(choice.rect) }),
               prior.rect.iou(choice.rect) > 0.58 {
                choice.id = prior.id
                if !tick.isMultiple(of: 3), let visible = choices.first(where: { $0.id == choice.id }),
                   visible.rect.iou(choice.rect) > 0.87 {
                    // Keep geometry and its actual thumbnail together for small jitter.
                    choice = Opportunity(id: visible.id, proposal: visible.proposal, preview: visible.preview,
                                         assessment: visible.assessment, gain: choice.gain)
                }
            }
            matched.append(choice)
        }
        let confirmed = matched.filter { candidate in previous.contains { $0.id == candidate.id } }
        previous = matched
        var ordered = choices.compactMap { old in confirmed.first { $0.id == old.id } }
        for candidate in confirmed where !ordered.contains(where: { $0.id == candidate.id }) {
            ordered.append(candidate)
        }
        if let first = confirmed.first, let incumbent = ordered.first,
           first.id != incumbent.id, first.gain > incumbent.gain + 0.06 {
            if challenger == first.id {
                ordered.removeAll { $0.id == first.id }
                ordered.insert(first, at: 0)
                challenger = nil
            } else { challenger = first.id }
        } else { challenger = nil }
        choices = ordered
    }
}

enum GuideCue: String, Sendable {
    case left = "Pan slightly left"
    case right = "Pan slightly right"
    case up = "Tilt slightly up"
    case down = "Tilt slightly down"
    case tighter = "Try a tighter field of view"
    case wider = "Widen the field of view"
    case aligned = "Aligned · Ready to capture"
    case checking = "Checking framing…"
    case lost = "Find the selected view again"
}

struct GuideMatch: Sendable {
    let region: CGRect?
    let cue: GuideCue
    static let lost = GuideMatch(region: nil, cue: .lost)
}

// Compare the originally selected pixels with new observations. Only
// translation and roughly uniform scale are supported. Never retarget.
struct FramingTarget: Sendable {
    let item: Opportunity
    let initialZoom: Double
    let reference: [Double]
    var desiredZoom: Double { initialZoom / max(item.rect.width, item.rect.height) }

    init?(_ item: Opportunity, zoom: Double) {
        guard let grid = LumaGrid(item.preview) else { return nil }
        self.item = item
        initialZoom = zoom
        reference = grid.patch(.frame, side: 12)
    }

    static func instruction(for box: CGRect) -> GuideCue {
        let dx = box.midX - 0.5, dy = box.midY - 0.5
        if max(abs(dx), abs(dy)) > 0.05 {
            if abs(dx) > abs(dy) { return dx > 0 ? .right : .left }
            return dy > 0 ? .down : .up
        }
        if max(box.width, box.height) < 0.93 { return .tighter }
        if max(box.width, box.height) > 1.06 { return .wider }
        return .aligned
    }

    func match(_ grid: LumaGrid, zoom: Double) -> GuideMatch {
        let ratio = zoom / initialZoom
        let w = item.rect.width * ratio, h = item.rect.height * ratio
        guard min(w, h) >= 0.18, max(w, h) <= 1.08 else { return .lost }
        let mean = reference.reduce(0, +) / Double(reference.count)
        let power = reference.reduce(0.0) { $0 + ($1 - mean) * ($1 - mean) }
        guard power > 0.30 else { return .lost }
        var results: [(CGRect, Double)] = []
        func offsets(_ length: Double) -> [Double] {
            let count = max(1, Int(ceil((1 - length) / 0.04)))
            return (0...count).map { (1 - length) * Double($0) / Double(count) }
        }
        func check(_ rect: CGRect) {
            let samples = grid.patch(rect, side: 12)
            let average = samples.reduce(0, +) / Double(samples.count)
            guard abs(average - mean) < 0.22 else { return }
            var dot = 0.0, norm = 0.0
            for i in samples.indices {
                let centered = samples[i] - average
                dot += centered * (reference[i] - mean)
                norm += centered * centered
            }
            let match = dot / sqrt(max(0.00001, norm * power))
            results.append((rect, match))
        }
        if abs(ratio - 1) < 0.01 { check(item.rect) }
        for x in offsets(w) {
            for y in offsets(h) { check(CGRect(x: x, y: y, width: w, height: h)) }
        }
        guard let best = results.max(by: { $0.1 < $1.1 }), best.1 > 0.80,
              !results.contains(where: { $0.0.iou(best.0) < 0.45 && best.1 - $0.1 < 0.065 })
        else { return .lost }
        return GuideMatch(region: best.0, cue: Self.instruction(for: best.0))
    }
}

struct GuideFilter {
    private(set) var match = GuideMatch.lost
    private var pending: GuideMatch?
    mutating func update(_ sample: GuideMatch) {
        if sample.cue == .lost { self = GuideFilter(); return }
        if sample.cue != .aligned || pending?.cue == .aligned { match = sample }
        else { match = GuideMatch(region: sample.region, cue: .checking) }
        pending = sample
    }
}
