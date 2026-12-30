import SwiftUI

struct CameraSettings: View {
    @Bindable var model: CameraViewModel
    @Environment(\.dismiss) private var dismiss
    #if DEBUG && targetEnvironment(simulator)
    @State private var performance = ProcessInfo.processInfo.arguments.contains("-FramerPerformance")
    #endif

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Start in", selection: $model.preferences.startingMode) {
                        ForEach(CameraMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Picker("After capture", selection: $model.preferences.behavior) {
                        ForEach(CaptureBehavior.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Frame", selection: $model.preferences.aspect) {
                        ForEach(PhotoAspect.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                } footer: {
                    switch model.preferences.behavior {
                    case .quick: Text("Saves the full original only. Open the last shot to export your chosen frame.")
                    case .review: Text("Choose what to keep after each shot. The full original includes the area outside your frame.")
                    case .saveAndReview: Text("Saves the full original and opens Review. Export a framed or edited copy separately.")
                    }
                }
                Section {
                    Toggle("Thirds grid", isOn: $model.preferences.grid)
                    Toggle("Level indicator", isOn: $model.preferences.level)
                    Toggle("Light and focus suggestions", isOn: $model.preferences.captureSuggestions)
                    Toggle("Haptic feedback", isOn: $model.preferences.haptics)
                    Toggle("Mirror front camera", isOn: $model.preferences.mirror)
                } footer: {
                    Text("Mirroring applies to both preview and photo on supported front cameras.")
                }
                #if DEBUG
                Section { NavigationLink("Performance") { PerformanceDiagnostics(model: model) } }
                #endif
                Section { Button("Reset Preferences", action: model.resetPreferences) }
            }
            #if DEBUG && targetEnvironment(simulator)
            .navigationDestination(isPresented: $performance) { PerformanceDiagnostics(model: model) }
            #endif
            .navigationTitle("Camera settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}

#if DEBUG
private struct PerformanceDiagnostics: View {
    let model: CameraViewModel
    @State private var samples = CameraPerformance.snapshot()
    @State private var pipeline = ""

    var body: some View {
        List {
            Section {
                Text("Recent milliseconds, newest first. Median and p95 use up to 60 samples per row. Display times estimate the next refresh. No images are recorded.")
                Text("Thermal state \(ProcessInfo.processInfo.thermalState.rawValue)")
                if !pipeline.isEmpty { Text(pipeline).font(.footnote) }
                Button("Clear timings") {
                    CameraPerformance.clear()
                    samples = [:]
                }
            }
            ForEach(CameraPerformance.Metric.allCases, id: \.self) { metric in
                VStack(alignment: .leading, spacing: 4) {
                    Text(metric.rawValue)
                    Text(samples[metric]?.summary ?? "—")
                        .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Performance")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            pipeline = await model.pipelineSummary()
            while !Task.isCancelled {
                samples = CameraPerformance.snapshot()
                do { try await Task.sleep(for: .seconds(1)) } catch { break }
            }
        }
    }
}
#endif
