import SwiftUI

struct GuidePanel: View {
    let model: CameraViewModel

    var body: some View {
        Group {
            if let shot = model.target {
                HStack(spacing: 12) {
                    Image(decorative: shot.item.preview, scale: 1)
                        .resizable().scaledToFit().frame(width: 46, height: 58)
                        .accessibilityLabel("Target framing")
                    VStack(alignment: .leading, spacing: 3) {
                        Text(shot.item.intent).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        direction.font(.subheadline.weight(.semibold))
                    }
                    .lineLimit(1).minimumScaleFactor(0.78)
                    Spacer(minLength: 0)
                    Button(action: model.endGuide) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.body).frame(width: 44, height: 44)
                            .background(.white.opacity(0.09), in: Circle())
                    }
                    .accessibilityLabel("Skip this shot and look for another")
                }
                .foregroundStyle(.white)
                .id(shot.item.id)
            } else {
                let scan = model.guide.inviteScan && !model.testing
                Label(
                    scan
                        ? "Slowly scan the scene"
                        : model.testing && model.discovery != nil ? "No clear shot here" : "Looking for a shot…",
                    systemImage: scan ? "arrow.left.and.right" : "viewfinder"
                )
                .font(.subheadline.weight(.medium))
            }
        }
        .animation(.easeOut(duration: 0.18), value: model.guide.phase)
    }

    @ViewBuilder private var direction: some View {
        if model.testing {
            Text("Suggested view")
        } else if model.zooming {
            Text("Checking framing…")
        } else if let factor = model.suggestedZoom {
            let displayed = model.controls.scale.displayed(factor)
            Button {
                model.zoom(to: factor, ramp: true)
            } label: {
                Label(
                    "Use \(displayed.formatted(.number.precision(.fractionLength(0...2))))× zoom",
                    systemImage: factor < model.controls.zoom ? "minus.magnifyingglass" : "plus.magnifyingglass"
                )
                .foregroundStyle(Color.signal)
                .padding(.horizontal, 10).frame(minHeight: 39)
                .background(Color.signal.opacity(0.12), in: Capsule())
            }
        } else if model.alignment.cue == .tighter || model.alignment.cue == .wider {
            Text("Zoom unavailable · Skip this shot")
        } else if model.guide.phase == .ready && !model.ready {
            Text("Checking camera…")
        } else if model.guide.phase == .found {
            Text("Frame this view")
        } else {
            let cue = model.alignment.cue
            Label(cue.rawValue, systemImage: cue.symbol)
                .foregroundStyle(model.ready ? Color.signal : .white)
                .contentTransition(.opacity)
        }
    }
}

struct GuideOverlay: View {
    let model: CameraViewModel

    var body: some View {
        GeometryReader { proxy in
            if let region = model.alignment.region {
                let box = region.pixels(in: proxy.size)
                let ready = model.ready
                let bounds = CGRect(origin: .zero, size: proxy.size)
                let visible = ready ? bounds : box.intersection(bounds)
                if !ready && region.area < 0.90 {
                    Path { path in
                        path.addRect(bounds)
                        path.addRect(visible)
                    }
                    .fill(.black.opacity(0.25), style: FillStyle(eoFill: true))
                }
                Path { path in
                    let frame = visible.insetBy(dx: 5, dy: 5)
                    for x in [frame.minX, frame.maxX] {
                        for y in [frame.minY, frame.maxY] {
                            path.move(to: CGPoint(x: x + (x < frame.midX ? 19 : -19), y: y))
                            path.addLine(to: CGPoint(x: x, y: y))
                            path.addLine(to: CGPoint(x: x, y: y + (y < frame.midY ? 19 : -19)))
                        }
                    }
                }
                .stroke(ready ? Color.signal : .white, style: StrokeStyle(lineWidth: ready ? 3 : 2, lineCap: .round))
                .shadow(color: .black.opacity(0.6), radius: 1)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
