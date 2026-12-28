import Foundation

extension RegionalAnalysis {
    struct Motif {
        let box: CGRect
        let idea: ShotIdea
        let strategy: Technique
        let support: Double
    }

    // At least two coherent, sustained changes across the width. A horizon
    // estimate alone could just be one straight edge in a crowded room.
    var layered: Bool {
        var breaks: [Int] = []
        for y in 1..<8 {
            let delta = (0..<8).map { x in cells[y * 8 + x].tone - cells[(y - 1) * 8 + x].tone }
            if delta.filter({ $0 > 0.085 }).count >= 6 || delta.filter({ $0 < -0.085 }).count >= 6 {
                breaks.append(y)
            }
        }
        return breaks.count >= 2 && breaks.last! - breaks.first! >= 2
    }

    // Find separate islands, even if other bright or saturated areas occur
    // elsewhere. A global min/max or an average histogram loses that distinction.
    var motifs: [Motif] {
        let mean = cells.reduce(0.0) { $0 + $1.tone } / Double(cells.count)
        let texture = cells.reduce(0.0) { $0 + $1.texture } / Double(cells.count)
        var all: [Motif] = []
        func collect(
            _ idea: ShotIdea, _ strategy: Technique, threshold: Double, contrast: Double,
            measure: (Cell) -> Double
        ) {
            let values = cells.map(measure)
            var visited = Set<Int>()
            for start in cells.indices where !visited.contains(start) && values[start] >= threshold {
                var group = [start]
                visited.insert(start)
                var i = 0
                while i < group.count {
                    let a = group[i]
                    i += 1
                    for b in [a - 8, a + 8, a - 1, a + 1]
                    where cells.indices.contains(b) && abs(a % 8 - b % 8) <= 1 && values[b] >= threshold
                        && !visited.contains(b)
                    {
                        if strategy == .accent {
                            guard let first = cells[start].hue, let next = cells[b].hue,
                                abs(first - next) <= 1 || abs(first - next) == 11
                            else { continue }
                        }
                        group.append(b)
                        visited.insert(b)
                    }
                }
                guard (2...15).contains(group.count) else { continue }
                let box = group.reduce(CGRect.null) { $0.union(cells[$1].box) }
                let fill = Double(group.count) / (64 * box.area)
                guard fill > 0.52, box.margin >= 0.06 else { continue }
                let ring = cells.indices.filter {
                    box.insetBy(dx: -0.126, dy: -0.126).contains(cells[$0].box.centerPoint) && !group.contains($0)
                }
                guard ring.count >= 6 else { continue }
                let inside = group.reduce(0.0) { $0 + values[$1] } / Double(group.count)
                let surround = ring.reduce(0.0) { $0 + values[$1] } / Double(ring.count)
                let difference = inside - surround
                guard difference > contrast,
                    ring.filter({ values[$0] < inside - contrast * 0.5 }).count * 4 >= ring.count * 3
                else { continue }
                let support = 0.45 + 0.23 * fill + 0.20 * min(1.5, difference / contrast)
                all.append(Motif(box: box, idea: idea, strategy: strategy, support: support))
            }
        }
        collect(.light, .light, threshold: mean + 0.18, contrast: 0.24) { $0.tone }
        collect(.shadow, .light, threshold: 0.18 - mean, contrast: 0.24) { -$0.tone }
        collect(.accent, .accent, threshold: 0.32, contrast: 0.20) { $0.hue == nil ? 0 : $0.chroma }
        collect(.detail, .detail, threshold: max(0.15, texture * 1.8), contrast: 0.115) { $0.texture }
        return all.sorted { $0.support > $1.support }
    }
}

extension RegionalAnalysis {
    // A change of light across a relatively smooth area, with a detailed
    // foreground immediately beneath it. Keep both sides of the light boundary.
    var litBackdrop: CGRect? {
        var best: (CGRect, Double)?
        for split in 3...5 {
            let top = split - 3
            let means = (0..<8).map { x in
                (top..<split).reduce(0.0) { $0 + cells[$1 * 8 + x].tone } / 3
            }
            for x in 2...6 where abs(means[x] - means[x - 1]) > 0.15 {
                let left = min(3, max(0, x - 2))
                let upper = cells.filter {
                    (left..<(left + 5)).contains(Int($0.box.midX * 8)) && (top..<split).contains(Int($0.box.midY * 8))
                }
                let lower = cells.filter {
                    (left..<(left + 5)).contains(Int($0.box.midX * 8))
                        && (split..<(split + 3)).contains(Int($0.box.midY * 8))
                }
                guard upper.filter({ $0.texture < 0.045 }).count >= 10,
                    lower.filter({ $0.texture > 0.11 }).count >= 6,
                    lower.filter({ $0.tone < max(means[x - 1], means[x]) - 0.12 }).count >= 6
                else { continue }
                let span = 0.66
                let origin = Double(left + 5) / 8 - span
                let y = min(1 - span, Double(split) / 8 - 0.30)
                let frame = CGRect(x: max(0, origin), y: y, width: span, height: span)
                let score = abs(means[x] - means[x - 1])
                if score > (best?.1 ?? 0) { best = (frame, score) }
            }
        }
        return best?.0
    }

    func colorPair(_ proposal: Proposal) -> String? {
        guard let pair = proposal.evidence.first(where: { $0.technique == .color }) else { return nil }
        let names = [
            "red", "orange", "yellow", "lime", "green", "teal", "cyan", "blue", "blue", "violet", "pink", "pink",
        ]
        let colors = pair.regions.compactMap { box -> String? in
            let point = cells.first { box.contains($0.box.relative(to: proposal.rect).centerPoint) }
            guard let point, let hue = point.hue, point.chroma > 0.20 else { return nil }
            return names[hue]
        }
        guard colors.count == 2 && colors[0] != colors[1] else { return nil }
        return colors[0].capitalized + " against " + colors[1]
    }
}
