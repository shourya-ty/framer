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
    var interruption: CGRect?
    var subjectBrightness: Double?
    var subjectContrast = 0.0, subjectEnergy = 0.0, clearSurround = 0.0
    var symmetry: Double { max(leftRight, topBottom) }
    var hasStructure: Bool { contrast > 0.045 && localContrast > 0.009 }
}

// One small raster per assessment. All public rectangles use top-left
// normalized viewfinder coordinates. No camera storage is retained.
struct LumaGrid: Sendable {
    static let side = 64
    let values: [Double]

    let colors: [SIMD3<Double>]

    init?(_ image: CGImage) {
        let n = Self.side
        guard let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
        guard let p = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        self.init(rgb: { x, y in
            let i = (y * n + x) * 4
            return SIMD3(Double(p[i]), Double(p[i+1]), Double(p[i+2])) / 255
        })
    }

    init(rgb: (Int, Int) -> SIMD3<Double>) {
        colors = (0..<(Self.side * Self.side)).map { rgb($0 % Self.side, $0 / Self.side) }
        values = colors.map { 0.2126 * $0.x + 0.7152 * $0.y + 0.0722 * $0.z }
    }

    init(sample: (Int, Int) -> Double) {
        values = (0..<(Self.side * Self.side)).map { sample($0 % Self.side, $0 / Self.side) }
        colors = []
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
        var interior = 0.0, exterior = 0.0, quietOutside = 0.0
        var mirrorX = 0.0, mirrorY = 0.0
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
                if x > 0 { mirrorX += abs((v - data[i-1]) + (data[y*n+n-x] - data[y*n+n-x-1])) }
                if y > 0 { mirrorY += abs((v - data[i-n]) + (data[(n-y)*n+x] - data[(n-y-1)*n+x])) }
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
                    exterior += v
                    if edge < 0.045 { quietOutside += 1 }
                } else {
                    interior += v
                    m.subjectEnergy += edge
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
        if backgroundCount < count {
            m.subjectBrightness = interior / (count - backgroundCount)
            m.subjectContrast = abs(interior / (count - backgroundCount) - exterior / max(1, backgroundCount))
            m.subjectEnergy /= count - backgroundCount
            m.clearSurround = quietOutside / max(1, backgroundCount)
        }
        m.quietArea /= count
        if energy > 0 { m.centroid = CGPoint(x: sx / energy, y: sy / energy) }
        m.balance = max(0, 1 - 2 * hypot(m.centroid.x - 0.5, m.centroid.y - 0.5))
        let norm = count * max(0.04, m.contrast)
        func reflection(_ difference: Double, _ edges: Double, _ fraction: Double) -> Double {
            guard fraction > 0.19, energy * fraction > 8, m.contrast > 0.055 else { return 0 }
            let agreement = 1 - edges / (2 * energy * fraction)
            guard agreement >= 0.62 else { return 0 }
            return max(0, 0.60 * (1 - difference / norm) + 0.40 * agreement)
        }
        m.leftRight = reflection(m.leftRight, mirrorX, m.verticalEdges)
        m.topBottom = reflection(m.topBottom, mirrorY, m.horizontalEdges)
        if m.localContrast > 0.035 {
            let x = Self.rhythm(columns)
            let y = Self.rhythm(rows)
            let best = x.score >= y.score ? x : y
            m.repetition = best.score
            if let gap = best.gap {
                let t = Double(gap) / Double(n)
                m.interruption = x.score >= y.score ? CGRect(x: t, y: 0, width: 1.0/32, height: 1)
                                                    : CGRect(x: 0, y: t, width: 1, height: 1.0/32)
            }
        }
        return m
    }

    // Find a run of regularly spaced, prominent edges. Allow one missing beat
    // only with evidence on both sides. Reject isolated pairs and flat profiles.
    static func rhythm(_ profile: [Double]) -> (score: Double, gap: Int?) {
        let mean = profile.reduce(0, +) / Double(profile.count)
        guard mean > 0.22 else { return (0, nil) }
        let peaks = (1..<(profile.count-1)).filter {
            profile[$0] > 1.35 * mean && profile[$0] > profile[$0-1] && profile[$0] >= profile[$0+1]
        }
        guard peaks.count >= 4 else { return (0, nil) }
        var best = (0.0, Int?.none)
        for lag in 3...min(10, profile.count / 4) {
            var dot = 0.0, energy = 0.0
            for i in lag..<profile.count {
                let a = profile[i] - mean, b = profile[i-lag] - mean
                dot += a * b
                energy += a*a + b*b
            }
            let correlation = 2 * dot / max(0.001, energy)
            guard correlation > 0.42 else { continue }
            for start in peaks {
                var last = start, hits = 1, gap: Int?
                for p in peaks where p > last {
                    let delta = p - last
                    if delta == 2 * lag && hits >= 2 && gap == nil { gap = last + lag }
                    else if abs(delta - lag) > (lag >= 5 ? 1 : 0) { continue }
                    last = p
                    hits += 1
                }
                guard hits >= 4, last - start >= profile.count / 2 else { continue }
                let score = 0.62 * correlation + 0.38 * Double(hits) / Double(peaks.count)
                if score > best.0 { best = (score, gap.flatMap { last - $0 >= 2 * lag ? $0 : nil }) }
            }
        }
        return best
    }
}
