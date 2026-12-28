import Foundation

enum GuideCue: String, Sendable {
    case left = "Pan slightly left"
    case right = "Pan slightly right"
    case up = "Tilt slightly up"
    case down = "Tilt slightly down"
    case tighter = "Zoom in"
    case wider = "Zoom out"
    case aligned = "Ready to capture"
    case checking = "Hold steady"
    case lost = "Find this view again"

    var symbol: String {
        switch self {
        case .left: "arrow.left"
        case .right: "arrow.right"
        case .up: "arrow.up"
        case .down: "arrow.down"
        case .tighter: "plus.magnifyingglass"
        case .wider: "minus.magnifyingglass"
        case .aligned: "checkmark.circle.fill"
        case .checking: "viewfinder"
        case .lost: "scope"
        }
    }
}

struct GuideMatch: Sendable {
    let region: CGRect?
    let cue: GuideCue
    static let lost = GuideMatch(region: nil, cue: .lost)
}

// Register against the original photograph, never against the previous match.
// The hardware ratio predicts scale. Pixels must still confirm the change.
struct FramingTarget: Sendable {
    let item: Opportunity
    let initialZoom: Double
    private let reference: [Double]
    private let quality: SceneMetrics
    private let colors: [SIMD3<Double>]
    private static let side = 14
    var desiredZoom: Double { initialZoom / max(item.rect.width, item.rect.height) }

    init?(_ item: Opportunity, zoom: Double) {
        guard zoom > 0, let grid = LumaGrid(item.preview) else { return nil }
        self.item = item
        initialZoom = zoom
        quality = grid.measure(.frame)
        reference = grid.patch(.frame, side: Self.side)
        colors = grid.colors
    }

    static func instruction(for box: CGRect) -> GuideCue {
        let dx = box.midX - 0.5, dy = box.midY - 0.5
        let span = max(box.width, box.height)
        if span > 1.045 { return .wider }
        // Center closely enough that zooming about the optical center
        // won't magnify a large offset.
        if max(abs(dx), abs(dy)) > 0.034 * span {
            if abs(dx) > abs(dy) { return dx > 0 ? .right : .left }
            return dy > 0 ? .down : .up
        }
        if span < 0.96 { return .tighter }
        return .aligned
    }

    func match(_ grid: LumaGrid, zoom: Double, faces: [CGRect] = []) -> GuideMatch {
        let ratio = zoom / initialZoom
        let w = item.rect.width * ratio, h = item.rect.height * ratio
        guard min(w, h) >= 0.32, max(w, h) <= 1.22 else { return .lost }
        var results: [(CGRect, Double)] = []
        func check(_ x: Double, _ y: Double) {
            let rect = CGRect(x: x, y: y, width: w, height: h)
            guard rect.intersection(.frame).area > rect.area * 0.70 else { return }
            let live = grid.patch(rect, side: Self.side)
            var a = 0.0, b = 0.0, aa = 0.0, bb = 0.0, ab = 0.0, count = 0.0
            for i in live.indices {
                let u = x + (Double(i % Self.side) + 0.5) * w / Double(Self.side)
                let v = y + (Double(i / Self.side) + 0.5) * h / Double(Self.side)
                if u < 0 || v < 0 || u >= 1 || v >= 1 { continue }
                let r = reference[i], l = live[i]
                a += r
                b += l
                aa += r * r
                bb += l * l
                ab += r * l
                count += 1
            }
            let power = aa - a * a / count, observed = bb - b * b / count
            guard power > count * 0.002, observed > 0.25 * power,
                abs(a - b) < count * 0.20
            else { return }
            let correlation = (ab - a * b / count) / sqrt(power * observed)
            results.append((rect, correlation))
        }
        if abs(ratio - 1) < 0.005 { check(item.rect.minX, item.rect.minY) }
        check((1 - w) / 2, (1 - h) / 2)
        // Search beyond the edges too. An offset full-frame reference can
        // still tell us which way to pan, even with one edge out of view.
        let step = min(w, h) * 0.054
        for x in stride(from: -0.16 * w, through: 1 - w * 0.84, by: step) {
            for y in stride(from: -0.16 * h, through: 1 - h * 0.84, by: step) {
                check(x, y)
            }
        }
        guard let coarse = results.max(by: { $0.1 < $1.1 }), coarse.1 > 0.49 else { return .lost }
        // Thin high-contrast edges can peak between coarse samples.
        // Refine several separate peaks on uncertain views before giving
        // up. Always check a plausible distant rival for ambiguity.
        var peaks = [coarse]
        let attempts = coarse.1 < 0.90 ? 4 : 2
        while peaks.count < attempts {
            let rival = results.lazy.filter { candidate in
                candidate.1 > max(0.39, coarse.1 - 0.25)
                    && !peaks.contains {
                        candidate.0.iou($0.0) > 0.86
                    }
            }.max(by: { $0.1 < $1.1 })
            guard let rival else { break }
            peaks.append(rival)
        }
        for peak in peaks {
            for i in -3...3 {
                for j in -3...3 {
                    check(peak.0.minX + Double(i) * step / 4, peak.0.minY + Double(j) * step / 4)
                }
            }
        }
        guard let best = results.max(by: { $0.1 < $1.1 }), best.1 > 0.79,
            !results.contains(where: { candidate in
                let overlap = candidate.0.iou(best.0)
                let gap = best.1 - candidate.1
                // A nearly identical repeat can still overlap most of a full-frame reference.
                return (overlap < 0.51 && gap < 0.065) || (overlap < 0.78 && gap < 0.016)
            })
        else { return .lost }
        let cue = Self.instruction(for: best.0)
        if cue == .aligned {
            guard best.1 > 0.90, stillIntact(grid, in: best.0), facesPresent(faces) else { return .lost }
        }
        return GuideMatch(region: best.0, cue: cue)
    }

    // The background can stay registered even when a person walks away.
    // Each intended face needs a distinct, fresh observation.
    private func facesPresent(_ faces: [CGRect]) -> Bool {
        var available = faces
        for face in item.proposal.subjects where face.kind == .face {
            guard
                let index = available.indices.max(by: {
                    available[$0].iou(face.box) < available[$1].iou(face.box)
                }), available[index].iou(face.box) > 0.36, available[index].margin > 0.015
            else { return false }
            available.remove(at: index)
        }
        return true
    }

    // Correlation alone survives severe contrast loss and small occlusions.
    // Check local residuals and the color relationship before lighting up.
    private func stillIntact(_ grid: LumaGrid, in box: CGRect) -> Bool {
        let samples = grid.patch(box, side: Self.side)
        let delta = zip(samples, reference).map(-)
        let shift = delta.reduce(0, +) / Double(delta.count)
        let residual = delta.map { abs($0 - shift) }
        guard abs(shift) < 0.13, residual.reduce(0, +) < Double(delta.count) * 0.066,
            residual.filter({ $0 > 0.23 }).count < 8
        else { return false }
        let current = grid.measure(.frame)
        guard current.hasStructure, current.contrast > quality.contrast * 0.66,
            current.localContrast > quality.localContrast * 0.48
        else { return false }
        if grid.colors.isEmpty { return true }
        let n = LumaGrid.side
        var change = 0.0
        for i in colors.indices {
            let x = Int(box.minX * Double(n) + (Double(i % n) + 0.5) * box.width)
            let y = Int(box.minY * Double(n) + (Double(i / n) + 0.5) * box.height)
            guard (0..<n).contains(x), (0..<n).contains(y) else { continue }
            let d = grid.colors[y * n + x] - colors[i]
            change += abs(d.x - d.y) + abs(d.y - d.z)
        }
        return change < 0.15 * Double(colors.count)
    }
}
