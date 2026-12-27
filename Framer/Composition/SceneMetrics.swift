import Foundation
import CoreGraphics

extension CGRect {
    static let frame = CGRect(x: 0, y: 0, width: 1, height: 1)
    var centerPoint: CGPoint { CGPoint(x: midX, y: midY) }
    func pixels(in size: CGSize) -> CGRect {
        applying(CGAffineTransform(scaleX: size.width, y: size.height))
    }
}

struct SceneMetrics: Sendable {
    var brightness = 0.0, shadows = 0.0, highlights = 0.0
    var contrast = 0.0, localContrast = 0.0, fineDetail = 0.0
    var horizontalEdges = 0.0, verticalEdges = 0.0
    var balance = 0.0, leftRight = 0.0, topBottom = 0.0, repetition = 0.0
    var quietArea = 0.0, borderEnergy = 0.0, backgroundEdges = 0.0
    var centroid = CGPoint(x: 0.5, y: 0.5)
    var symmetry: Double { max(leftRight, topBottom) }
    var hasStructure: Bool { contrast > 0.045 && localContrast > 0.009 }
}

// One small raster per assessment. All public rectangles use top-left
// normalized viewfinder coordinates. No camera storage is retained.
struct LumaGrid: Sendable {
    static let side = 64
    let values: [Double]

    init?(_ image: CGImage) {
        let n = Self.side
        guard let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
        guard let p = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        values = (0..<(n * n)).map { Double(p[$0]) / 255 }
    }

    init(sample: (Int, Int) -> Double) {
        values = (0..<(Self.side * Self.side)).map { sample($0 % Self.side, $0 / Self.side) }
    }

    func patch(_ rect: CGRect, side: Int) -> [Double] {
        let n = Self.side
        // Interpolate about pixel centers so opposite sides of a mirror
        // axis have equal weight, including for non-integral sample steps.
        func axis(_ origin: Double, _ span: Double) -> [(Int, Int, Double)] {
            (0..<side).map { i in
                let position = origin + span * (Double(i) + 0.5) / Double(side)
                let t = max(0, min(Double(n - 1), position * Double(n) - 0.5))
                return (Int(t), min(n - 1, Int(t) + 1), t - floor(t))
            }
        }
        let xs = axis(rect.minX, rect.width)
        var data: [Double] = []
        data.reserveCapacity(side * side)
        for (y, nextY, fy) in axis(rect.minY, rect.height) {
            for (x, nextX, fx) in xs {
                let top = values[y*n + x] * (1 - fx) + values[y*n + nextX] * fx
                let bottom = values[nextY*n + x] * (1 - fx) + values[nextY*n + nextX] * fx
                data.append(top * (1 - fy) + bottom * fy)
            }
        }
        return data
    }

    // Rank spatially separated detail pockets, independent of face/object requests.
    var detailCenters: [CGPoint] {
        var peaks: [(CGPoint, Double)] = []
        for y in 0..<4 {
            for x in 0..<4 {
                let rect = CGRect(x: Double(x)/4, y: Double(y)/4, width: 0.25, height: 0.25)
                let samples = patch(rect, side: 12)
                let mean = samples.reduce(0, +) / Double(samples.count)
                let contrast = samples.reduce(0.0) { $0 + abs($1 - mean) } / Double(samples.count)
                if contrast > 0.07 { peaks.append((rect.centerPoint, contrast)) }
            }
        }
        return Array(peaks.sorted { $0.1 > $1.1 }.prefix(3).map(\.0))
    }

    func measure(_ rect: CGRect, subject: CGRect? = nil) -> SceneMetrics {
        let n = 32
        let data = patch(rect, side: n)
        let count = Double(n * n)
        var m = SceneMetrics()
        let mean = data.reduce(0, +) / count
        m.brightness = mean
        var energy = 0.0, sx = 0.0, sy = 0.0, backgroundCount = 0.0
        var columns = Array(repeating: 0.0, count: n)
        var rows = columns
        for y in 0..<n {
            for x in 0..<n {
                let i = y * n + x
                let v = data[i]
                m.contrast += (v - mean) * (v - mean)
                if v < 0.025 { m.shadows += 1 }
                if v > 0.975 { m.highlights += 1 }
                m.leftRight += abs(v - data[y * n + n - 1 - x])
                m.topBottom += abs(v - data[(n - 1 - y) * n + x])
                let dx = x == 0 ? 0 : abs(v - data[i - 1])
                let dy = y == 0 ? 0 : abs(v - data[i - n])
                columns[x] += dx
                rows[y] += dy
                let edge = dx + dy
                let px = (Double(x) + 0.5) / Double(n), py = (Double(y) + 0.5) / Double(n)
                if x > 0 && x < n - 1 && y > 0 && y < n - 1 {
                    m.fineDetail += abs(4 * v - data[i - 1] - data[i + 1] - data[i - n] - data[i + n])
                }
                if edge < 0.035 { m.quietArea += 1 }
                if min(px, py, 1 - px, 1 - py) < 0.09 { m.borderEnergy += edge }
                if subject?.contains(CGPoint(x: px, y: py)) != true {
                    backgroundCount += 1
                    m.backgroundEdges += edge
                }
                sx += px * edge
                sy += py * edge
                energy += edge
            }
        }
        m.contrast = sqrt(m.contrast / count)
        m.shadows /= count
        m.highlights /= count
        m.localContrast = energy / count
        m.fineDetail /= Double((n - 2) * (n - 2))
        m.horizontalEdges = rows.reduce(0, +) / max(energy, 0.0001)
        m.verticalEdges = columns.reduce(0, +) / max(energy, 0.0001)
        m.borderEnergy /= max(energy, 0.0001)
        m.backgroundEdges /= max(backgroundCount, 1)
        m.quietArea /= count
        if energy > 0 { m.centroid = CGPoint(x: sx / energy, y: sy / energy) }
        m.balance = max(0, 1 - 2 * hypot(m.centroid.x - 0.5, m.centroid.y - 0.5))
        let norm = count * max(0.04, m.contrast)
        m.leftRight = m.verticalEdges > 0.19 ? max(0, 1 - m.leftRight / norm) : 0
        m.topBottom = m.horizontalEdges > 0.19 ? max(0, 1 - m.topBottom / norm) : 0
        m.repetition = max(periodicity(columns), periodicity(rows))
        return m
    }

    // Require several peaks plus modulation around the mean. A constant
    // gradient or one isolated edge isn't evidence of repeating structure.
    private func periodicity(_ profile: [Double]) -> Double {
        let mean = profile.reduce(0, +) / Double(profile.count)
        guard mean > 0.3, profile.filter({ $0 > 1.45 * mean }).count >= 3 else { return 0 }
        let a = profile.map { $0 - mean }
        var best = 0.0
        for lag in 3...8 {
            var dot = 0.0, energy = 0.0
            for i in lag..<a.count {
                dot += a[i] * a[i - lag]
                energy += a[i] * a[i] + a[i - lag] * a[i - lag]
            }
            best = max(best, 2 * dot / max(0.001, energy))
        }
        return best
    }
}
