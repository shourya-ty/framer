import SwiftUI

struct CoachVerdict: View {
    let model: CameraViewModel

    @State private var showingWhy = false

    var body: some View {
        VStack(spacing: 2) {
            if let value = model.verdict, value.verdict != .uncertain,
               value.placement == nil || model.tracker.misses == 0 {
                let action = RecommendationEngine().coaching(value, stableAngle: model.level)
                Button {
                    showingWhy = true
                } label: {
                    VStack(spacing: 2) {
                        HStack(spacing: 6) {
                            Text(value.verdict.rawValue)
                                .foregroundStyle(value.verdict == .strong ? Color.signal : .white)
                            if !value.why.isEmpty || action != nil { Image(systemName: "info.circle") }
                        }.font(.subheadline.weight(.semibold))
                        let text = action ?? (value.verdict == .strong || value.strength?.technique.placementOnly == true
                            ? "" : value.explanation)
                        if !text.isEmpty { Text(text).font(.caption).lineLimit(2).minimumScaleFactor(0.85) }
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(value.why.isEmpty && action == nil)
                .accessibilityHint("Why this works")
                .onChange(of: showingWhy) { model.explaining = showingWhy }
                    .onDisappear { model.explaining = false }
                    .sheet(isPresented: $showingWhy) {
                    NavigationStack {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) {
                                if let action {
                                    Text(action).font(.headline)
                                    if value.action == nil {
                                        Text("A steady tilt is visible alongside prominent horizontal edges. Leveling them can make the scene feel steadier.")
                                    }
                                }
                                if !value.why.isEmpty { Text(value.why) }
                                if let reason = model.captureAdvice.explanation, action == nil {
                                    Text(reason).foregroundStyle(.secondary)
                                }
                                if let strength = value.strength, value.action != nil { Text(strength.technique.why) }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                        }
                        .navigationTitle("Why this works")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { Button("Done") { showingWhy = false } }
                    }
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .presentationDetents([.medium, .large])
                }
            } else if model.discovery?.original.verdict == .strong ||
                        (model.checking && model.discovery == nil) {
                Text("Checking the frame…").font(.caption).foregroundStyle(.secondary)
            } else if model.tracker.locked {
                Text(model.tracker.misses > 0 ? "Finding subject…" : "Subject locked")
            } else if model.testing {
                Text("No clear cue yet").font(.caption).foregroundStyle(.secondary)
            } else if !model.raw.isEmpty {
                Text("Hold a subject to lock").font(.caption)
            }
        }
    }
}
