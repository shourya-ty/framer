#if DEBUG
import Foundation
import CoreGraphics

// Replay the same cues a photographer sees. A step moves only the instructed
// axis. No access to the selected crop coordinates when steering the view.
struct GuideSimulation: Sendable {
    struct Result: Sendable {
        let image: CGImage
        let path: [String]
        let times: [Double]
        let phase: GuideSession.Phase
        let overlap: Double
    }

    actor Worker {
        func simulate(image: CGImage, shot: Opportunity) throws -> Result {
            var simulation = GuideSimulation(source: image)
            return try simulation.run(shot)
        }
    }

    let source: CGImage
    var center = CGPoint(x: 0.5, y: 0.5)
    var zoom = 1.0

    func view() throws -> CGImage {
        let scale = min(1, 640 / Double(max(source.width, source.height)))
        let w = Int((Double(source.width) * scale).rounded())
        let h = Int((Double(source.height) * scale).rounded())
        guard
            let ctx = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8,
                bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw CocoaError(.fileWriteUnknown) }
        // Unknown pixels outside the original view are neutral gray.
        ctx.setFillColor(gray: 0.5, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .high
        ctx.draw(
            source,
            in: CGRect(
                x: Double(w) * (0.5 - center.x * zoom),
                y: Double(h) * (0.5 - (1 - center.y) * zoom),
                width: Double(w) * zoom, height: Double(h) * zoom))
        guard let result = ctx.makeImage() else { throw CocoaError(.fileWriteUnknown) }
        return result
    }

    mutating func run(_ item: Opportunity) throws -> Result {
        var session = GuideSession()
        session.consider([item], zoom: zoom)
        session.consider([item], zoom: zoom)
        guard let target = session.target else { throw CocoaError(.fileReadUnknown) }
        var previous = GuideCue.checking
        var path: [String] = []
        var endpoint = source
        var times: [Double] = []
        var visible = CGRect.frame
        for i in 0..<22 {
            try Task.checkCancellation()
            let span = 1 / zoom
            visible = CGRect(x: center.x - span / 2, y: center.y - span / 2, width: span, height: span)
            endpoint = try view()
            var faces: [CGRect] = []
            if item.proposal.subjects.contains(where: { $0.kind == .face }) {
                let scene = try VisionAnalyzer().analyze(endpoint)
                let layout = CompositionAnalyzer().analyze(scene, viewport: scene.imageSize)
                faces = layout.subjects.filter { $0.kind == .face }.map(\.box)
            }
            let start = ProcessInfo.processInfo.systemUptime
            guard let grid = LumaGrid(endpoint) else { throw CocoaError(.fileReadUnknown) }
            session.observe(target.match(grid, zoom: zoom, faces: faces))
            times.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
            let cue = session.alignment.cue
            if cue != previous || i == 0 { path.append(cue.rawValue) }
            previous = cue
            if cue == .lost || cue == .aligned { break }
            let step = (i.isMultiple(of: 2) ? 0.044 : 0.036) / zoom
            switch cue {
            case .left: center.x -= step
            case .right: center.x += step
            case .up: center.y -= step
            case .down: center.y += step
            case .tighter, .wider:
                zoom = target.desiredZoom
                session.invalidate()
            default: break
            }
        }
        return Result(image: endpoint, path: path, times: times, phase: session.phase, overlap: item.rect.iou(visible))
    }
}
#endif
