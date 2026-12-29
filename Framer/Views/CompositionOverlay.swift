import SwiftUI

struct CompositionOverlay: View {
    let model: CameraViewModel

    private var rawBoxes: [CGRect] {
        guard let scene = model.scene,
              let converter = CoordinateConverter(upright: scene.imageSize,
                                                  viewport: model.testing ? scene.imageSize : model.viewport)
        else { return [] }
        return scene.subjects.compactMap { converter.map($0.visionBox) }
    }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            if model.selecting || (model.diagnostics && model.compareBoxes) {
                let boxes = model.selecting ? SubjectTracker.candidates(model.raw).map(\.box) : rawBoxes
                Canvas { context, size in
                    for box in boxes {
                        let rect = box.applying(CGAffineTransform(scaleX: size.width, y: size.height))
                        context.stroke(Path(rect), with: .color(model.selecting ? .signal : .orange),
                                       style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    }
                }
            }
            if model.coaching, let subject = model.tracker.current {
                let locked = model.tracker.locked
                let frame = subject.box.applying(CGAffineTransform(scaleX: size.width, y: size.height))
                Corners()
                    .stroke(locked ? Color.signal : .white.opacity(0.86), lineWidth: locked ? 2 : 1.4)
                    .frame(width: frame.width, height: frame.height)
                    .overlay {
                        Circle().fill(locked ? Color.signal : .white).frame(width: 5, height: 5)
                    }
                    .shadow(color: .black.opacity(0.5), radius: 1)
                    .position(x: frame.midX, y: frame.midY)
                    .opacity(model.tracker.misses == 0 ? 1 : 0.4)
                    .animation(.linear(duration: 0.09), value: frame)
                    .id(model.tracker.switches)
            }
            if model.diagnostics { DiagnosticsView(model: model).padding(8) }
        }
        .allowsHitTesting(false)
    }
}

private struct Corners: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let length = min(16, rect.width / 4, rect.height / 4)
        for x in [rect.minX, rect.maxX] {
            for y in [rect.minY, rect.maxY] {
                path.move(to: CGPoint(x: x + (x == rect.minX ? length : -length), y: y))
                path.addLine(to: CGPoint(x: x, y: y))
                path.addLine(to: CGPoint(x: x, y: y + (y == rect.minY ? length : -length)))
            }
        }
        return path
    }
}

struct DiagnosticsView: View {
    let model: CameraViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if !model.testing {
                let state = model.controls.device
                Text(model.controls.lens)
                Text(model.timing)
                Text("Thermal \(ProcessInfo.processInfo.thermalState.rawValue) · \(model.geometry.degrees)°")
                Text(String(format: "ISO %.0f · %.1f ms · %+.2f EV", state.iso, state.seconds * 1000, model.controls.bias))
                if let kelvin = state.kelvin { Text(String(format: "WB %.0f K · lens %.2f", kelvin, state.lensPosition)) }
                if let reason = model.captureAdvice.explanation { Text(reason) }
                if model.captureAdvice.subjectMoving { Text("Possible subject motion") }
                if let proposal = model.suggestion {
                    let e = proposal.evidence
                    Text(String(format: "Upper white %.0f%% · subject %.2f", e.brightTop * 100,
                                e.metrics.subjectBrightness ?? 0))
                }
                Text(String(format: "HW %.2f   UI %.2f×", model.controls.zoom,
                            model.controls.scale.displayed(model.controls.zoom)))
            }
            if let scene = model.scene {
                let speed = model.testing ? "still" : model.rate.map { String(format: "%.1f Hz", $0) } ?? "— Hz"
                Text("\(speed)  ·  \(String(format: "%.0f ms", scene.latencyMS))")
                Text("Faces \(scene.subjects.filter { $0.kind == .face }.count)  Regions \(scene.subjects.filter { $0.kind == .salient }.count)")
                Text("Switches \(model.tracker.switches)  Misses \(model.tracker.misses)")
                if model.compareBoxes { Text("Dashed = raw · corners = stable").foregroundStyle(.orange) }
                if let primary = model.tracker.current {
                    Text(String(format: "%@ (%.2f, %.2f)", primary.kind.rawValue, primary.center.x, primary.center.y))
                    Text(String(format: "Thirds %.0f%%  d %.3f", primary.alignment * 100, primary.distance))
                }
                Text(scene.horizon.map { String(format: "Roll %+.1f°  conf %.2f", $0.clockwiseDegrees, $0.confidence) } ?? "Horizon —")
                if let result = model.discovery {
                    if model.mode == .guide { Text("Guide \(String(describing: model.guide.phase)) · \(result.choices.count) ideas") }
                    let value = result.original
                    let m = value.metrics
                    Text(value.learned.map { String(format: "Apple %+.2f", $0.overall) + ($0.utility ? " utility" : "") } ?? "Rules only")
                    Text(String(format: "Appeal %.2f · risk %.2f", value.appeal, value.framingRisk))
                    Text(String(format: "Light %.2f · contrast %.2f", m.brightness, m.contrast))
                    Text(String(format: "Dark %.2f · bright %.2f", m.shadows, m.highlights))
                    Text(String(format: "Detail %.2f · quiet %.2f", m.fineDetail, m.quietArea))
                    Text(String(format: "Rhythm %.2f · edge %.2f", m.repetition, m.borderEnergy))
                    Text(String(format: "Balance %.2f · mirror %.2f", m.balance, m.symmetry))
                    Text(String(format: "%.0f ms · %d crops · %d scores", result.elapsed * 1000, result.evaluated, result.requests))
                    Text(String(format: "%.1f ms features · %d windows", result.trace.featureMS, result.trace.windows))
                    ForEach(Array(value.observations.prefix(3).enumerated()), id: \.offset) { _, feature in
                        Text(String(format: "%@ evidence %.2f fit %.2f", feature.technique.rawValue, feature.evidence, feature.fit))
                    }
                    if let checked = result.trace.shortlist.first { Text("Crop " + checked) }
                    if let rejected = result.trace.rejected.last { Text("Rejected " + rejected) }
                    if !model.testing { Text(String(format: "Interval %.1fs", model.budget.interval)) }
                }
                if !scene.failures.isEmpty { Text("Unavailable: " + scene.failures.joined(separator: ", ")) }
            } else {
                Text(model.analysisFailed ? "Vision failed" : model.mode.analyzes ? "Waiting for frames" : "Vision off")
            }
        }
        .font(.caption2.monospaced())
        .padding(9)
        .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct ThirdsGrid: View {
    var body: some View {
        Canvas { context, size in
            var path = Path()
            for fraction in [1.0 / 3, 2.0 / 3] {
                let x = fraction * size.width
                let y = fraction * size.height
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
            }
            context.stroke(path, with: .color(.white.opacity(0.52)), lineWidth: 0.7)
        }
    }
}
