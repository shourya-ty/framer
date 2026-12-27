import SwiftUI

struct CompositionOverlay: View {
    let composition: Composition
    let boxes: Bool

    var body: some View {
        Canvas { context, size in
            if boxes {
                for (index, region) in composition.subjects.enumerated().reversed() {
                    let rect = region.box.applying(CGAffineTransform(scaleX: size.width, y: size.height))
                    let color = index == 0 ? Color.signal : Color.white.opacity(0.75)
                    context.stroke(Path(roundedRect: rect, cornerRadius: 6), with: .color(color),
                                   lineWidth: index == 0 ? 1.6 : 1)
                }
            }
            if let primary = composition.primary {
                let x = primary.center.x * size.width, y = primary.center.y * size.height
                let marker = Path(ellipseIn: CGRect(x: x - 4, y: y - 4, width: 8, height: 8))
                context.stroke(marker, with: .color(.black.opacity(0.5)), lineWidth: 2)
                context.fill(marker, with: .color(.signal))
            }
        }
    }
}

struct DiagnosticsView: View {
    let model: CameraViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let scene = model.scene, let composition = model.composition {
                let speed = model.testing ? "still" : model.rate.map { String(format: "%.1f Hz", $0) } ?? "— Hz"
                Text("\(speed)  ·  \(String(format: "%.0f ms", scene.latencyMS))")
                Text("Faces \(scene.subjects.filter { $0.kind == .face }.count)  Regions \(scene.subjects.filter { $0.kind == .salient }.count)")
                if let primary = composition.primary {
                    Text(String(format: "%@  (%.2f, %.2f)", primary.kind.rawValue, primary.center.x, primary.center.y))
                    Text(String(format: "Thirds %.0f%%  d %.3f", primary.alignment * 100, primary.distance))
                } else { Text("No visible subject") }
                Text(scene.horizon.map { String(format: "Roll %+.1f°  conf %.2f", $0.clockwiseDegrees, $0.confidence) } ?? "Horizon —")
                if let advice = model.advice { Text(advice.measurement) }
                if !scene.failures.isEmpty { Text("Unavailable: " + scene.failures.joined(separator: ", ")) }
            } else { Text(model.analysisFailed ? "Vision failed" : "Waiting for frames") }
        }
        .font(.caption2.monospaced())
        .padding(10)
        .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 8))
    }
}
