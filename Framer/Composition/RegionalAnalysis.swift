import Foundation

extension CGRect {
    func relative(to rect: CGRect) -> CGRect {
        CGRect(
            x: (minX - rect.minX) / rect.width, y: (minY - rect.minY) / rect.height,
            width: width / rect.width, height: height / rect.height)
    }

    var margin: Double { min(minX, minY, 1 - maxX, 1 - maxY) }
}

// Shared across windows. The 8 x 8 cells keep broad color and tone relationships
// separate from the fine edges used for rhythm, contours and convergence.
struct RegionalAnalysis {
    struct Cell {
        let box: CGRect
        let tone: Double
        let texture: Double
        let hue: Int?
        let chroma: Double
    }

    let cells: [Cell]
    let structures: [TechniqueEvidence]
    let axes: [CGRect]
    let bands: [CGRect]

    init(grid: LumaGrid, subjects: [Placement], explore: Bool) {
        var tiles: [Cell] = []
        for row in 0..<8 {
            for col in 0..<8 {
                var tone = 0.0, texture = 0.0
                var color = SIMD3<Double>.zero
                for y in row * 8..<(row + 1) * 8 {
                    for x in col * 8..<(col + 1) * 8 {
                        let i = y * 64 + x
                        let v = grid.values[i]
                        tone += v
                        if x > 0 { texture += abs(v - grid.values[i - 1]) }
                        if y > 0 { texture += abs(v - grid.values[i - 64]) }
                        if !grid.colors.isEmpty { color += grid.colors[i] }
                    }
                }
                color /= 64
                let chroma = color.max() - color.min()
                let angle = atan2(sqrt(3.0) * (color.y - color.z), 2 * color.x - color.y - color.z)
                let hue =
                    chroma > 0.115 && chroma > color.max() * 0.31 ? (Int((angle * 6 / .pi).rounded()) + 12) % 12 : nil
                let rect = CGRect(x: Double(col) / 8, y: Double(row) / 8, width: 0.125, height: 0.125)
                tiles.append(Cell(box: rect, tone: tone / 64, texture: texture / 64, hue: hue, chroma: chroma))
            }
        }
        cells = tiles
        var found: [TechniqueEvidence] = []
        if let pair = Self.pair(grid, subjects) { found.append(pair) }
        let geometry = StructuralAnalysis(grid)
        if let frame = geometry.enclosure() { found.append(frame) }
        if let lines = geometry.convergence(subjects: subjects) { found.append(lines) }
        var repeats = geometry.patterns()
        if repeats.isEmpty, let seams = geometry.repeatedSeams() { repeats.append(seams) }
        found += repeats
        structures = found
        axes = explore ? geometry.mirrorWindows() : []
        bands = explore ? geometry.patternWindows() + repeats.flatMap(\.regions) : []
    }

    var busiestBorder: (String, CGRect)? {
        let trims = [
            ("left", CGRect(x: 0.125, y: 0, width: 0.875, height: 1)),
            ("right", CGRect(x: 0, y: 0, width: 0.875, height: 1)),
            ("top", CGRect(x: 0, y: 0.125, width: 1, height: 0.875)),
            ("bottom", CGRect(x: 0, y: 0, width: 1, height: 0.875)),
        ]
        let energy = cells.reduce(0.0) { $0 + $1.texture }
        let borders = trims.map { _, rect in
            cells.filter { !rect.contains($0.box.centerPoint) }.reduce(0.0) { $0 + $1.texture }
        }
        guard let i = borders.indices.max(by: { borders[$0] < borders[$1] }), borders[i] > 0.24 * energy else {
            return nil
        }
        return trims[i]
    }

    // Require two disjoint, visually different elements. A pair of detections
    // alone says nothing about their relationship.
    private static func pair(_ grid: LumaGrid, _ subjects: [Placement]) -> TechniqueEvidence? {
        let items = subjects.prefix(5).filter { $0.box.area >= 0.012 && $0.box.area < 0.47 }.map {
            ($0.box, grid.measure($0.box))
        }
        var best: TechniqueEvidence?
        for (i, a) in items.enumerated() {
            for b in items.dropFirst(i + 1) where !a.0.intersects(b.0) {
                let distance = hypot(a.0.midX - b.0.midX, a.0.midY - b.0.midY)
                guard distance > 0.22, distance < 0.85 else { continue }
                let tone = abs(a.1.brightness - b.1.brightness) / 0.40
                let texture = abs(a.1.localContrast - b.1.localContrast) / 0.21
                let scale = max(a.0.area, b.0.area) / min(a.0.area, b.0.area)
                let difference = max(tone, texture, scale >= 4 ? min(1, (tone + texture) * 0.85) : 0)
                guard difference >= 0.70 else { continue }
                let pair = TechniqueEvidence(.contrast, difference, 0.95, [a.0, b.0])
                if pair.strength > (best?.strength ?? 0) { best = pair }
            }
        }
        return best
    }

    func observations(in rect: CGRect) -> [TechniqueEvidence] {
        var result: [TechniqueEvidence] = []
        for item in structures where item.regions.allSatisfy(rect.contains) {
            let local = item.regions.map { $0.relative(to: rect) }
            let box = local.reduce(CGRect.null) { $0.union($1) }
            let balance = 1 - hypot(box.midX - 0.5, box.midY - 0.5)
            let fit = item.fit * (0.58 + 0.42 * balance) * min(1, 0.65 + sqrt(box.area) * 0.6)
            result.append(TechniqueEvidence(item.technique, item.evidence, fit, local))
        }
        let visible = cells.filter { rect.contains($0.box.centerPoint) }
        if let palette = Self.palette(visible, rect) {
            result.append(palette)
        } else if let accent = Self.accent(visible, rect) {
            result.append(accent)
        }
        if let surfaces = Self.surfaces(visible, rect) { result.append(surfaces) }
        if let light = Self.light(visible, rect) { result.append(light) }
        return result
    }

    private static func surfaces(_ cells: [Cell], _ rect: CGRect) -> TechniqueEvidence? {
        // Compare adjacent broad areas, requiring consistency within each half.
        guard cells.count >= 16 else { return nil }
        for across in [true, false] {
            let a = cells.filter { across ? $0.box.midX < rect.midX : $0.box.midY < rect.midY }
            let b = cells.filter { across ? $0.box.midX >= rect.midX : $0.box.midY >= rect.midY }
            for (smooth, rough) in [(a, b), (b, a)] {
                let quiet = smooth.filter { $0.texture < 0.036 }
                let detail = rough.filter { $0.texture > 0.115 }
                guard quiet.count * 3 >= smooth.count * 2, detail.count * 2 >= rough.count,
                    !quiet.isEmpty, !detail.isEmpty
                else { continue }
                let evidence = Double(quiet.count + detail.count) / Double(cells.count)
                let regions = [quiet, detail].map { group in
                    group.reduce(CGRect.null) { $0.union($1.box) }.intersection(rect).relative(to: rect)
                }
                return TechniqueEvidence(.surfaces, evidence, 0.96, regions)
            }
        }
        return nil
    }

    private static func accent(_ cells: [Cell], _ rect: CGRect) -> TechniqueEvidence? {
        guard cells.count >= 12, let peak = cells.max(by: { $0.chroma < $1.chroma }),
            peak.chroma > 0.38, let hue = peak.hue
        else { return nil }
        let vivid = cells.filter { $0.chroma > peak.chroma * 0.56 }
        guard vivid.count <= cells.count / 5, !vivid.isEmpty,
            vivid.allSatisfy({
                guard let h = $0.hue else { return false }
                return abs(h - hue) <= 1 || abs(h - hue) == 11
            })
        else { return nil }
        let box = vivid.reduce(CGRect.null) { $0.union($1.box) }.relative(to: rect)
        let surround = cells.reduce(0.0) { $0 + $1.chroma } / Double(cells.count)
        guard box.margin >= 0.025, box.area < 0.22, peak.chroma > surround * 3 else { return nil }
        return TechniqueEvidence(.accent, (peak.chroma - surround) / 0.45, 0.84 + min(0.16, box.margin), [box])
    }

    private static func palette(_ cells: [Cell], _ rect: CGRect) -> TechniqueEvidence? {
        var bins = Array(repeating: [Cell](), count: 12)
        for cell in cells {
            if let hue = cell.hue { bins[hue].append(cell) }
        }
        let n = Double(cells.count)
        let saturated = bins.reduce(0) { $0 + $1.count }
        guard saturated >= 6 else { return nil }
        func distance(_ a: Int, _ b: Int) -> Int { min(abs(a - b), 12 - abs(a - b)) }
        func cluster(_ h: Int) -> [Cell] { bins[h] + bins[(h + 1) % 12] + bins[(h + 11) % 12] }
        let order = bins.indices.sorted { bins[$0].count > bins[$1].count }
        guard let first = order.first,
            let second = order.first(where: { !bins[$0].isEmpty && distance(first, $0) >= 3 })
        else { return nil }
        let a = cluster(first), b = cluster(second)
        let purity = Double(a.count + b.count) / Double(saturated)
        let pairedAccents = distance(first, second) >= 5 && min(a.count, b.count) >= 4 && purity > 0.68
        guard
            pairedAccents
                || (purity > 0.78 && Double(saturated) >= n * 0.30 && Double(min(a.count, b.count)) >= max(3, n * 0.09))
        else { return nil }
        func core(_ group: [Cell]) -> CGRect? {
            let x = group.reduce(0.0) { $0 + $1.box.midX } / Double(group.count)
            let y = group.reduce(0.0) { $0 + $1.box.midY } / Double(group.count)
            let center = group.min {
                hypot($0.box.midX - x, $0.box.midY - y) < hypot($1.box.midX - x, $1.box.midY - y)
            }!
            let neighbors = group.filter { hypot($0.box.midX - center.box.midX, $0.box.midY - center.box.midY) < 0.18 }
            guard neighbors.count >= 3 else { return nil }
            return center.box.relative(to: rect)
        }
        guard let left = core(a), let right = core(b) else { return nil }
        let space = hypot(left.midX - right.midX, left.midY - right.midY)
        guard space > 0.27 else { return nil }
        let coverage = Double(a.count + b.count) / n
        let fit = 0.41 + 0.44 * coverage + min(0.15, space * 0.26)
        if pairedAccents && coverage < 0.4 {
            return TechniqueEvidence(.color, 0.75 + 0.25 * purity, 0.82, [left, right])
        }
        return TechniqueEvidence(.color, purity, fit, [left, right])
    }

    // Compare an interior accent to its immediate ring and the larger surround.
    private static func light(_ cells: [Cell], _ rect: CGRect) -> TechniqueEvidence? {
        guard cells.count >= 12 else { return nil }
        let mean = cells.reduce(0.0) { $0 + $1.tone } / Double(cells.count)
        guard let peak = cells.max(by: { abs($0.tone - mean) < abs($1.tone - mean) }),
            abs(peak.tone - mean) > 0.30
        else { return nil }
        let sign = peak.tone > mean ? 1.0 : -1.0
        let group = cells.filter { ($0.tone - mean) * sign > 0.20 }
        guard group.count >= 2, group.count * 4 <= cells.count else { return nil }
        let box = group.reduce(CGRect.null) { $0.union($1.box) }
        let local = box.relative(to: rect)
        guard box.minX - rect.minX >= 0.08, box.minY - rect.minY >= 0.08,
            rect.maxX - box.maxX >= 0.08, rect.maxY - box.maxY >= 0.08, Double(group.count) / 64 > box.area * 0.53
        else { return nil }
        let ring = cells.filter {
            box.insetBy(dx: -0.13, dy: -0.13).contains($0.box.centerPoint) && !box.contains($0.box.centerPoint)
        }
        guard !ring.isEmpty else { return nil }
        let surround = ring.reduce(0.0) { $0 + $1.tone } / Double(ring.count)
        let contrast = sign * (peak.tone - surround)
        guard contrast > 0.31 else { return nil }
        return TechniqueEvidence(.light, contrast / 0.49, 0.93 - abs(local.area - 0.12), [local])
    }
}
