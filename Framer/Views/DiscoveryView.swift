import SwiftUI

struct CoachVerdict: View {
    let model: CameraViewModel

    var body: some View {
        VStack(spacing: 2) {
            if let value = model.verdict, value.verdict != .uncertain,
               value.placement == nil || model.tracker.misses == 0 {
                Text(value.verdict.rawValue)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(value.verdict == .strong ? Color.signal : .white)
                let text = explanation(value)
                if !text.isEmpty { Text(text).font(.caption).foregroundStyle(.secondary) }
            } else if model.discovery?.original.verdict == .strong ||
                        (model.checking && model.discovery == nil) {
                Text("Checking the frame…").font(.caption).foregroundStyle(.secondary)
            } else if let advice = model.advice {
                Text(advice.text).font(.subheadline).foregroundStyle(Color.signal)
            } else if model.tracker.locked {
                Text(model.tracker.misses > 0 ? "Finding subject…" : "Subject locked")
            } else if model.testing || model.discovery != nil {
                Text("No clear cue yet").font(.caption).foregroundStyle(.secondary)
            } else if !model.raw.isEmpty {
                Text("Hold a subject to lock").font(.caption)
            }
        }
    }

    private func explanation(_ value: PhotoAssessment) -> String {
        if value.verdict == .strong { return value.explanation }
        if value.framingRisk > 0 { return value.explanation }
        if let advice = model.advice, advice.priority >= 60, advice.kind != .space { return advice.text }
        return value.explanation
    }
}

struct ExplorePanel: View {
    let model: CameraViewModel
    var body: some View {
        if let target = model.target {
            HStack(spacing: 10) {
                Image(decorative: target.item.preview, scale: 1)
                    .resizable().scaledToFit().frame(width: 54, height: 58)
                VStack(alignment: .leading, spacing: 3) {
                    Text(target.item.technique.rawValue).font(.caption.bold()).foregroundStyle(Color.signal)
                    if model.testing {
                        Text(target.item.technique.reason)
                    } else {
                        Text(model.zooming ? "Checking framing…" : model.alignment.cue.rawValue)
                    }
                    if !model.testing, model.alignment.cue == .tighter, !model.zooming,
                       model.controls.scale.bounds.contains(target.desiredZoom) {
                        Button(String(format: "Use %.2g× zoom", model.controls.scale.displayed(target.desiredZoom))) {
                            model.zoom(to: target.desiredZoom, ramp: true)
                        }.foregroundStyle(Color.signal)
                    } else if target.item.technique != .original {
                        Text("Guide only · Saves full photo").foregroundStyle(.secondary).font(.caption2)
                    }
                }
                Spacer(minLength: 0)
                Button(action: model.endGuide) {
                    Image(systemName: "xmark.circle.fill").font(.title2).frame(width: 44, height: 44)
                }.accessibilityLabel("End guided capture")
            }
            .font(.caption).foregroundStyle(.white)
            .frame(maxWidth: .infinity)
        } else if let best = model.choices.first {
            VStack(spacing: 5) {
                HStack(spacing: 7) {
                    ForEach(model.choices) { item in
                        Button { model.select(item) } label: {
                            HStack(spacing: 5) {
                                Image(decorative: item.preview, scale: 1)
                                    .resizable().scaledToFit().frame(width: 42, height: 43)
                                Text(item.technique.rawValue).font(.caption2.weight(.medium))
                                    .lineLimit(1).minimumScaleFactor(0.75)
                            }
                            .padding(.horizontal, 5).padding(.vertical, 3)
                            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
                            .overlay {
                                if item.id == best.id {
                                    RoundedRectangle(cornerRadius: 9).stroke(Color.signal, lineWidth: 1)
                                }
                            }
                        }
                        .accessibilityHint(item.technique.reason)
                    }
                }
                Text(best.technique.reason).font(.caption).foregroundStyle(Color.signal)
            }.foregroundStyle(.white)
        } else {
            Label(model.discovery == nil ? "Looking for frames…" : "No distinct alternative yet",
                  systemImage: "viewfinder")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct ExploreOverlay: View {
    let model: CameraViewModel
    var body: some View {
        GeometryReader { proxy in
            let rect = model.target == nil ? model.choices.first?.rect : model.alignment.region
            if let rect {
                let box = rect.pixels(in: proxy.size)
                let aligned = model.alignment.cue == .aligned
                Rectangle()
                    .strokeBorder(aligned ? Color.signal : .white.opacity(0.92), lineWidth: 1.5)
                    .shadow(color: .black.opacity(0.55), radius: 1)
                    .frame(width: box.width, height: box.height)
                    .position(x: box.midX, y: box.midY)
                    .animation(.easeOut(duration: 0.18), value: rect)
            }
        }.allowsHitTesting(false)
    }
}
