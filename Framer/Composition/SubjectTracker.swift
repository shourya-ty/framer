import Foundation

private extension CGRect {
    var area: Double { isNull || isEmpty ? 0 : width * height }

    func iou(_ other: CGRect) -> Double {
        let overlap = intersection(other).area
        return overlap / max(area + other.area - overlap, .ulpOfOne)
    }
}

extension Placement {
    var strength: Double { box.area * confidence }

    // Reject implausible matches before comparing the remaining candidates.
    func affinity(to other: Placement) -> Double? {
        let overlap = box.iou(other.box)
        let distance = hypot(center.x - other.center.x, center.y - other.center.y)
        let scale = min(box.area, other.box.area) / max(box.area, other.box.area)
        let reach = min(0.22, max(0.075, sqrt(box.area) * 0.85))
        let sameSource = kind == other.kind
        guard scale >= 0.38, distance <= 0.26, overlap >= 0.20 || distance < reach,
              sameSource || (overlap >= 0.52 && scale >= 0.58) else { return nil }
        let proximity = max(0, 1 - distance / reach)
        return 0.45 * overlap + 0.30 * proximity + 0.15 * scale + (sameSource ? 0.10 : 0)
    }
}

// Tracks one provisional region, not a person's identity. All measurements
// use normalized, top-left coordinates in the visible frame.
struct SubjectTracker {
    struct Tuning {
        var switchAdvantage = 1.40
        var switchSamples = 3
        var toleratedMisses = 2
        var maximumGap = 0.75
        var quietWeight = 0.26
        var motionWeight = 0.88
    }

    var tuning = Tuning()
    private(set) var current: Placement?
    private(set) var locked = false
    private(set) var switches = 0
    private(set) var misses = 0
    private(set) var lastSeen = 0.0
    private var previousRaw: Placement?
    private var challenger: Placement?
    private var streak = 0

    static func candidates(_ ranked: [Placement]) -> [Placement] {
        let faces = ranked.filter { $0.kind == .face }
        return ranked.filter { candidate in
            guard candidate.kind == .salient else { return true }
            return !faces.contains { face in
                let shared = candidate.box.intersection(face.box).area
                return shared / face.box.area >= 0.70 || candidate.box.iou(face.box) >= 0.45
            }
        }
    }

    @discardableResult
    mutating func select(at point: CGPoint, in ranked: [Placement], time: Double) -> Bool {
        let hit = Self.candidates(ranked).filter { $0.box.contains(point) }
            .min { $0.box.area < $1.box.area }
        guard let hit else { return false }
        adopt(hit, time: time)
        locked = true
        return true
    }

    mutating func release() {
        locked = false
        resetChallenge()
    }

    mutating func lose() {
        current = nil
        previousRaw = nil
        misses = 0
        release()
    }

    @discardableResult
    mutating func update(_ ranked: [Placement], time: Double, scorer: CompositionScorer = .init()) -> Placement? {
        let options = Self.candidates(ranked)
        if time < lastSeen || time - lastSeen > tuning.maximumGap { lose() }
        guard let old = current, let reference = previousRaw else {
            if let first = options.first { adopt(first, time: time) }
            return current
        }

        let matches = options.compactMap { item in reference.affinity(to: item).map { (item, $0) } }
        guard let match = matches.max(by: { $0.1 < $1.1 })?.0 else {
            resetChallenge()
            misses += 1
            if misses > tuning.toleratedMisses {
                release()
                if let first = options.first { adopt(first, time: time) }
                else { lose() }
            }
            return current
        }

        if !locked, let first = options.first, first != match,
           (first.kind == .face && match.kind != .face) ||
           (first.kind == match.kind && first.strength > match.strength * tuning.switchAdvantage) {
            streak = challenger?.affinity(to: first) == nil ? 1 : streak + 1
            challenger = first
            if streak >= tuning.switchSamples {
                adopt(first, time: time)
                return current
            }
        } else {
            resetChallenge()
        }

        // Match against the last raw position. Filtering that position too
        // would make a fast-moving detection outrun its own association gate.
        let distance = hypot(old.center.x - match.center.x, old.center.y - match.center.y)
        let movement = min(1, max(0, (distance - 0.009) / 0.055))
        let weight = tuning.quietWeight + movement * (tuning.motionWeight - tuning.quietWeight)
        func blend(_ a: Double, _ b: Double) -> Double { a + (b - a) * weight }
        let box = CGRect(x: blend(old.box.minX, match.box.minX), y: blend(old.box.minY, match.box.minY),
                         width: blend(old.box.width, match.box.width), height: blend(old.box.height, match.box.height))
        current = scorer.measure(box, kind: match.kind, confidence: match.confidence)
        previousRaw = match
        lastSeen = time
        misses = 0
        return current
    }

    private mutating func adopt(_ item: Placement, time: Double) {
        if let previousRaw, previousRaw.affinity(to: item) == nil { switches += 1 }
        current = item
        previousRaw = item
        lastSeen = time
        misses = 0
        resetChallenge()
    }

    private mutating func resetChallenge() {
        challenger = nil
        streak = 0
    }
}
