#if DEBUG
import SwiftUI
import UniformTypeIdentifiers

struct StillComparisonView: View {
    let image: CGImage
    let result: Discovery
    let shot: Opportunity?
    let angle: Double?
    @Environment(\.dismiss) private var dismiss
    @State private var replay: GuideSimulation.Result?
    @State private var replayFailed = false
    @State private var importing = false
    @State private var baseline: StageComparison?
    @State private var failed = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Unguided").font(.headline)
                    preview(image)
                    Button("Load Stage 3 report…") { importing = true }
                    if failed { Text("Open the matching JSON from Tools/analyze --compare.").foregroundStyle(.orange) }
                    if let baseline {
                        Text("Stage 3 · " + baseline.verdict).font(.headline)
                        Text(baseline.advice)
                        ForEach(Array(baseline.choices.enumerated()), id: \.offset) { _, item in
                            let size = CGSize(width: image.width, height: image.height)
                            if let crop = image.cropping(to: item.rect.pixels(in: size).integral) {
                                preview(crop)
                                Text(item.label + " · " + item.reason)
                            }
                        }
                        if baseline.choices.isEmpty { Text("No cards") }
                        Divider()
                    }
                    let value = result.original
                    Text("Coach · " + value.verdict.rawValue).font(.headline)
                    Text(RecommendationEngine().coaching(value, stableAngle: angle) ?? value.explanation)
                    if let shot {
                        Text("Guide · " + shot.intent).font(.headline)
                        preview(shot.preview)
                        Text(String(format: "Reference at %.2f× relative zoom", 1 / shot.rect.width)).font(.caption)
                        Text("Simulated result").font(.headline)
                        if let replay {
                            preview(replay.image)
                            Text(replay.path.joined(separator: " → ")).font(.subheadline)
                            if replay.phase != .ready { Text("Reference not reached").foregroundStyle(.orange) }
                        } else if replayFailed {
                            Text("Simulation unavailable")
                        } else { ProgressView() }
                    } else {
                        Text("Guide · No current shot")
                    }
                    DisclosureGroup("Diagnostics") {
                        VStack(alignment: .leading) {
                            ForEach(Array(value.observations.enumerated()), id: \.offset) { _, feature in
                                Text(
                                    String(
                                        format: "%@ evidence %.2f fit %.2f", feature.technique.rawValue,
                                        feature.evidence, feature.fit))
                            }
                            Text(result.trace.shortlist.joined(separator: "\n"))
                            Text(result.trace.rejected.joined(separator: "\n"))
                        }.font(.caption.monospaced())
                    }
                }.padding()
            }
            .navigationTitle("Compare frames")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
        .task(id: shot?.id) {
            replay = nil
            replayFailed = false
            guard let shot else { return }
            do {
                let result = try await GuideSimulation.Worker().simulate(image: image, shot: shot)
                if !Task.isCancelled { replay = result }
            } catch {
                if !Task.isCancelled { replayFailed = true }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { selection in
            do {
                baseline = try StageComparison.read(selection.get(), matching: image)
                failed = false
            } catch { failed = true }
        }
    }

    private func preview(_ image: CGImage) -> some View {
        Image(decorative: image, scale: 1).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 260)
    }
}
#endif
