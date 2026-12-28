import Foundation

// Fixed-cost searches on the owned 64-square raster. Coordinates here are
// pixel indices until converted to normalized regions at the detector boundary.
struct StructuralAnalysis {
    let values: [Double]
    let dx: [Double]
    let dy: [Double]
    let columns: [Double]
    let rows: [Double]

    init(_ grid: LumaGrid) {
        let v = grid.values
        values = v
        var xEdges = Array(repeating: 0.0, count: v.count)
        var yEdges = xEdges
        var cols = Array(repeating: 0.0, count: 64)
        var lines = cols
        for y in 1..<64 {
            for x in 1..<64 {
                let i = y * 64 + x
                xEdges[i] = v[i] - v[i - 1]
                yEdges[i] = v[i] - v[i - 64]
                cols[x] += abs(xEdges[i])
                lines[y] += abs(yEdges[i])
            }
        }
        dx = xEdges
        dy = yEdges
        columns = cols
        rows = lines
    }

    // Vote by scan line so a slight tilt doesn't smear the repeating
    // sequence when columns are summed. Compare signed gradients to avoid
    // mistaking the opposite sides of a single stripe for a repetition.
    func patterns() -> [TechniqueEvidence] {
        var result: [TechniqueEvidence] = []
        for across in [true, false] {
            let edges = across ? dx : dy
            let step = across ? 1 : 64
            var support = Array(repeating: [Int](), count: 15)
            for j in stride(from: 1, through: 63, by: 2) {
                let start = across ? 64 * j : j
                var changes = 0
                for i in 1..<64 where abs(edges[start + i * step]) > 0.065 { changes += 1 }
                guard changes >= 7 else { continue }
                for lag in 3...14 {
                    var dot = 0.0, energy = 0.0, matches = 0
                    for i in (lag + 1)..<64 {
                        let a = edges[start + i * step], b = edges[start + (i - lag) * step]
                        dot += a * b
                        energy += a * a + b * b
                        if a * b > 0.004 { matches += 1 }
                    }
                    if matches >= 5 && 2 * dot > 0.49 * energy { support[lag].append(j) }
                }
            }
            guard let votes = support.max(by: { $0.count < $1.count }), votes.count >= 9,
                let first = votes.first, let last = votes.last
            else { continue }
            let span = max(0.50, Double(last - first + 2) / 64)
            let start = min(1 - span, max(0, Double(first + last) / 128 - span / 2))
            let strip =
                across
                ? CGRect(x: 0, y: start, width: 1, height: span)
                : CGRect(x: start, y: 0, width: span, height: 1)
            result.append(TechniqueEvidence(.pattern, 0.62 + Double(votes.count) / 80, 1, [strip]))
        }
        return result
    }

    // Perspective can change the spacing along a facade. Look for a run
    // of four dark seams with light returns on neighboring scan lines.
    // The run may expand slightly from one scan line to the next.
    func repeatedSeams() -> TechniqueEvidence? {
        var best: TechniqueEvidence?
        for across in [true, false] {
            let edges = across ? dx : dy
            let step = across ? 1 : 64
            var run = CGRect.null
            var lastPeriod = 0
            var lastLine = -10
            var votes = 0
            for j in 1..<64 {
                let start = across ? j * 64 : j
                var seams: [Int] = []
                for i in 1..<60 where edges[start + i * step] < -0.13 {
                    if let last = seams.last, i - last < 3 { continue }
                    if (1...3).contains(where: { edges[start + (i + $0) * step] > 0.13 }) { seams.append(i) }
                }
                guard seams.count >= 4 else { continue }
                for k in 0...(seams.count - 4) {
                    let period = (seams[k + 3] - seams[k] + 1) / 3
                    guard (5...14).contains(period),
                        (k..<(k + 3)).allSatisfy({ abs(seams[$0 + 1] - seams[$0] - period) <= 1 })
                    else { continue }
                    if abs(lastPeriod - period) > 2 || j - lastLine > 3 { run = .null; votes = 0 }
                    votes += 1
                    lastPeriod = period
                    lastLine = j
                    let start = Double(seams[k]) / 64, span = Double(seams[k + 3] - seams[k] + 3) / 64
                    let strip =
                        across
                        ? CGRect(x: start, y: Double(j) / 64, width: span, height: 1.0 / 64)
                        : CGRect(x: Double(j) / 64, y: start, width: 1.0 / 64, height: span)
                    run = run.union(strip)
                    let coverage = across ? run.height : run.width
                    guard votes >= 10, coverage >= 0.22, Double(votes) >= 0.58 * coverage * 64 else { break }
                    let evidence = 0.72 + Double(votes) / 80
                    if evidence > best?.evidence ?? 0 { best = TechniqueEvidence(.pattern, evidence, 1, [run]) }
                    break
                }
            }
        }
        return best
    }

    func patternWindows() -> [CGRect] {
        var hits: [(CGRect, Double)] = []
        for across in [true, false] {
            for origin in stride(from: 0, through: 32, by: 8) {
                var profile = Array(repeating: 0.0, count: 64)
                for i in 1..<64 {
                    for j in origin..<(origin + 32) {
                        profile[i] += abs(across ? dx[j * 64 + i] : dy[i * 64 + j])
                    }
                }
                let score = LumaGrid.rhythm(profile).score
                guard score > 0.60 else { continue }
                let start = Double(origin) / 64
                let strip =
                    across
                    ? CGRect(x: 0, y: start, width: 1, height: 0.5)
                    : CGRect(x: start, y: 0, width: 0.5, height: 1)
                hits.append((strip, score))
            }
        }
        return hits.sorted { $0.1 > $1.1 }.prefix(3).map(\.0)
    }

    func mirrorWindows() -> [CGRect] {
        var hits: [(CGRect, Double)] = []
        for across in [true, false] {
            for center in 17...47 {
                let radius = min(center, 64 - center, 25)
                var mismatch = 0.0, change = 0.0, edges = 0.0
                for k in 1..<radius {
                    for j in stride(from: 2, to: 63, by: 4) {
                        let a = across ? j * 64 + center - k - 1 : (center - k - 1) * 64 + j
                        let b = across ? j * 64 + center + k : (center + k) * 64 + j
                        let u = across ? dx[a + 1] : dy[a + 64]
                        let v = across ? dx[b] : dy[b]
                        mismatch += abs(values[a] - values[b]) + abs(u + v) * 0.5
                        change += abs(values[a] - values[across ? j * 64 + center : center * 64 + j])
                        edges += abs(u) + abs(v)
                    }
                }
                guard edges > 9, change > 12, mismatch < change * 1.1 else { continue }
                let t = Double(center - radius) / 64, span = Double(radius) / 32
                let box =
                    across
                    ? CGRect(x: t, y: 0, width: span, height: 1)
                    : CGRect(x: 0, y: t, width: 1, height: span)
                hits.append((box, 1 - mismatch / change))
            }
        }
        return hits.sorted { $0.1 > $1.1 }.prefix(4).map(\.0)
    }

    // Experimental. Require continuous sides with consistent polarity,
    // contrasting exterior and independent detail well inside the opening.
    func enclosure() -> TechniqueEvidence? {
        func pairs(_ profile: [Double]) -> [(Int, Int)] {
            let peaks = (4...60).filter {
                profile[$0] > 6 && profile[$0] >= profile[$0 - 1] && profile[$0] > profile[$0 + 1]
            }
            .sorted { profile[$0] > profile[$1] }.prefix(6)
            return peaks.flatMap { a in peaks.compactMap { b in b - a >= 22 ? (a, b) : nil } }
        }
        let horizontal = pairs(rows), vertical = pairs(columns)
        guard !horizontal.isEmpty && !vertical.isEmpty else { return nil }
        func side(_ a: Int, _ b: Int, _ index: Int, _ across: Bool) -> Double {
            var sum = 0.0
            for j in a..<b {
                let d = across ? dy[index * 64 + j] : dx[j * 64 + index]
                if abs(d) > 0.13 { sum += d > 0 ? 1 : -1 }
            }
            return sum / Double(b - a)
        }
        for (l, r) in vertical {
            for (t, b) in horizontal {
                let sides = [side(t, b, l, false), -side(t, b, r, false), side(l, r, t, true), -side(l, r, b, true)]
                guard sides.allSatisfy({ $0 > 0.74 }) || sides.allSatisfy({ $0 < -0.74 }) else { continue }
                var interior = 0.0, detail = 0, outside = 0.0
                for y in (t + 4)..<(b - 4) {
                    for x in (l + 4)..<(r - 4) {
                        let i = y * 64 + x
                        interior += values[i]
                        if abs(dx[i]) + abs(dy[i]) > 0.12 { detail += 1 }
                    }
                    outside += values[y * 64 + l - 3] + values[y * 64 + r + 2]
                }
                let count = Double((r - l - 8) * (b - t - 8))
                guard Double(detail) > count * 0.035, abs(interior / count - outside / Double(2 * (b - t - 8))) > 0.17
                else { continue }
                let rect = CGRect(
                    x: Double(l) / 64, y: Double(t) / 64, width: Double(r - l) / 64, height: Double(b - t) / 64)
                return TechniqueEvidence(.enclosure, sides.map(abs).min() ?? 0, 1, [rect])
            }
        }
        return nil
    }

    // Trace opposing diagonals from a possible destination. A bright or dark
    // boundary must persist with the same polarity over most of each ray.
    func convergence(subjects: [Placement]) -> TechniqueEvidence? {
        let density = dx.reduce(0) { $0 + (abs($1) > 0.12 ? 1 : 0) }
        guard density > 30, density < 1050 else { return nil }
        var targets = subjects.prefix(3).filter { $0.box.area < 0.15 }.map(\.center)
        for y in [20, 26, 32, 38, 44] {
            for x in [16, 24, 32, 40, 48] {
                targets.append(CGPoint(x: Double(x) / 64, y: Double(y) / 64))
            }
        }
        var best: TechniqueEvidence?
        for point in targets {
            let x = Int(point.x * 64), y = Int(point.y * 64)
            guard (12...51).contains(x), (10...53).contains(y) else { continue }
            var detail = 0
            for j in y - 4...y + 4 {
                for i in x - 4...x + 4 where abs(dx[j * 64 + i]) + abs(dy[j * 64 + i]) > 0.12 { detail += 1 }
            }
            guard detail >= 13, detail < 58 else { continue }
            for sign in [1, -1] {
                let length = min(32, sign == 1 ? 63 - y : y)
                guard length >= 24 else { continue }
                func ray(_ direction: Int) -> (Double, Int) {
                    var best = (0.0, x)
                    for step in 3...10 {
                        let end = x + direction * step * length / 10
                        guard (2...61).contains(end) else { continue }
                        var matches = 0
                        for offset in 5...length {
                            let i = (y + sign * offset) * 64 + x + direction * step * offset / 10
                            let gradient = values[i + 2] - values[i - 2]
                            if abs(gradient) > 0.12 { matches += gradient > 0 ? 1 : -1 }
                        }
                        let support = Double(abs(matches)) / Double(length - 4)
                        if support > best.0 { best = (support, end) }
                    }
                    return best
                }
                let left = ray(-1), right = ray(1)
                let evidence = min(left.0, right.0)
                guard evidence >= 0.81, evidence > (best?.evidence ?? 0) else { continue }
                let ends = [(x, y), (left.1, y + sign * length), (right.1, y + sign * length)]
                let points = ends.map {
                    CGRect(x: Double($0.0) / 64, y: Double($0.1) / 64, width: 1.0 / 64, height: 1.0 / 64)
                }
                best = TechniqueEvidence(.lines, evidence, 1, points)
            }
        }
        return best
    }
}
