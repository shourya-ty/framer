import Foundation

struct GuideFilter {
    private(set) var match = GuideMatch.lost
    private var previous: GuideCue?
    private var lastDirection: GuideCue?

    mutating func update(_ sample: GuideMatch) {
        if sample.cue == .lost { self = GuideFilter(); return }
        var cue = sample.cue
        let movement: [GuideCue] = [.left, .right, .up, .down]
        if let box = sample.region, !box.isEmpty, movement.contains(cue), let lastDirection {
            // Finish one axis before switching to the other. A diagonal
            // approach should not alternate pan and tilt on every sample.
            let tolerance = 0.034 * max(box.width, box.height)
            switch lastDirection {
            case .left where box.midX < 0.5 - tolerance,
                .right where box.midX > 0.5 + tolerance,
                .up where box.midY < 0.5 - tolerance,
                .down where box.midY > 0.5 + tolerance:
                cue = lastDirection
            default: break
            }
        }
        defer { previous = cue }
        let reversal: Bool
        switch (lastDirection, cue) {
        case (.left, .right), (.right, .left), (.up, .down), (.down, .up),
            (.wider, .tighter), (.tighter, .wider):
            reversal = true
        default: reversal = false
        }
        // Revoke readiness on the first miss. Require confirmation before
        // declaring readiness, reversing, or correcting a just-aligned shot.
        if previous != cue && (cue == .aligned || reversal || previous == .aligned) {
            match = GuideMatch(region: sample.region, cue: .checking)
        } else {
            match = GuideMatch(region: sample.region, cue: cue)
            if cue != .aligned { lastDirection = cue }
        }
    }
}

struct GuideSession {
    enum Phase { case searching, found, guiding, refining, ready, lost, captured }

    private(set) var phase = Phase.searching
    private(set) var target: FramingTarget?
    private(set) var alignment = GuideMatch.lost
    private var filter = GuideFilter()
    private var pending: (proposal: Proposal, idea: ShotIdea?)?
    private var skipped: [Proposal] = []
    private var emptyCount = 0
    var inviteScan: Bool { emptyCount >= 2 }

    private func resembles(_ a: Proposal, _ b: Proposal) -> Bool {
        guard !a.signature.isEmpty,
            a.signature.count == b.signature.count
        else { return false }
        let difference = zip(a.signature, b.signature).map(-)
        let offset = difference.reduce(0, +) / Double(difference.count)
        let residual = difference.reduce(0.0) { $0 + abs($1 - offset) } / Double(difference.count)
        // The same shot may fill the view after a user-applied zoom.
        return abs(offset) < 0.16 && (residual < 0.045 || (a.rect.iou(b.rect) > 0.67 && residual < 0.105))
    }

    mutating func consider(_ ideas: [Opportunity], zoom: Double, still: Bool = false) {
        guard target == nil, phase != .captured else { return }
        guard
            let shot = ideas.first(where: { idea in
                !skipped.contains { resembles(idea.proposal, $0) }
            })
        else {
            pending = nil
            emptyCount += 1
            return
        }
        emptyCount = 0
        if still
            || (pending.map {
                resembles($0.proposal, shot.proposal) && $0.idea == shot.idea && $0.proposal.rect.iou(shot.rect) > 0.67
            } ?? false)
        {
            pin(shot, zoom: zoom)
        } else {
            pending = (shot.proposal, shot.idea)
        }
    }

    mutating func pin(_ item: Opportunity, zoom: Double) {
        guard target == nil, let shot = FramingTarget(item, zoom: zoom) else { return }
        pending = nil
        target = shot
        phase = .found
        alignment = GuideMatch(region: item.rect, cue: .checking)
    }

    mutating func observe(_ sample: GuideMatch) {
        guard target != nil else { return }
        filter.update(sample)
        alignment = filter.match
        switch alignment.cue {
        case .lost: phase = .lost
        case .aligned: phase = .ready
        case .checking: phase = .refining
        default: phase = .guiding
        }
    }

    mutating func invalidate() {
        pending = nil
        filter = GuideFilter()
        alignment = .lost
        if target != nil { phase = .lost }
    }

    mutating func recheckSettings() {
        invalidate()
        guard target != nil else { return }
        phase = .refining
        alignment = GuideMatch(region: nil, cue: .checking)
    }

    #if DEBUG
    mutating func restoreStill() {
        guard let target else { return }
        alignment = GuideMatch(region: target.item.rect, cue: .checking)
        phase = .found
    }
    #endif

    mutating func skip() {
        if let target {
            skipped.append(target.item.proposal)
            skipped = Array(skipped.suffix(5))
        }
        target = nil
        phase = .searching
        invalidate()
    }

    mutating func capture() {
        self = GuideSession()
        phase = .captured
    }
}
