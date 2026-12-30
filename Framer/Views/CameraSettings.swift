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
                    Picker("Default mode", selection: $model.preferences.startingMode) {
                        ForEach(CameraMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Aspect ratio", selection: $model.preferences.aspect) {
                        ForEach(PhotoAspect.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Toggle("Mirror front camera", isOn: $model.preferences.mirror)
                    Picker("After capture", selection: $model.preferences.behavior) {
                        ForEach(CaptureBehavior.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                } header: { Text("Camera") } footer: {
                    switch model.preferences.behavior {
                    case .quick: Text("Save the full original while you keep shooting. Export your frame from the thumbnail.")
                    case .review: Text("Review each shot before saving. The original includes everything outside your chosen frame.")
                    case .saveAndReview: Text("Save the full original and open Review. Edits are saved separately.")
                    }
                }
                Section("Composition") {
                    Toggle("Thirds grid", isOn: $model.preferences.grid)
                    Toggle("Level", isOn: $model.preferences.level)
                }
                Section("Guidance") {
                    Toggle("Light and focus suggestions", isOn: $model.preferences.captureSuggestions)
                    Toggle("Haptic feedback", isOn: $model.preferences.haptics)
                }
                Section("General") {
                    NavigationLink("How to use Framer") { CameraHelp() }
                    NavigationLink("Privacy") {
                        List {
                            Text("Camera analysis and editing run on this iPhone. Framer doesn’t save live frames or upload your photographs.")
                            Text("Saving uses add-only access to Photos. The system picker shares only what you choose. Photos may download an original from iCloud.")
                            Text("Keep Framer open until saves finish. Pending shots and the most recent saved preview stay in memory.")
                            Text("A quick retake can keep the camera active for up to three seconds in Review. Leaving the app stops the camera.")
                        }.navigationTitle("Privacy").navigationBarTitleDisplayMode(.inline)
                    }
                    #if DEBUG
                    NavigationLink("Performance") { PerformanceDiagnostics(model: model) }
                    #endif
                    Button("Reset Preferences", action: model.resetPreferences)
                }
            }
            .tint(.signal)
            #if DEBUG && targetEnvironment(simulator)
            .navigationDestination(isPresented: $performance) { PerformanceDiagnostics(model: model) }
            #endif
            .navigationTitle("Camera settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}

struct CameraHelp: View {
    var body: some View {
        List {
            Section("Shooting") {
                ForEach(CameraMode.allCases, id: \.self) { mode in
                    VStack(alignment: .leading, spacing: Studio.gap) {
                        Text(mode.rawValue).font(.headline)
                        Text(mode.instruction).foregroundStyle(Color.quiet)
                    }
                }
            }
            Section("Controls") {
                Text("Tap or swipe the modes. Tap to focus, pinch to zoom or use ± for brightness. Open the options menu for the timer and grid.")
                Text("Hold a detected subject in Coach to track its framing. This leaves camera focus independent. Tap a tip to learn why.")
                Text("In Guide, tap the reference to enlarge it or Skip to keep looking. Apply suggested zoom yourself. Shoot whenever you like.")
            }
            Section("Review") {
                Text("Tap the photo to hide or show controls. Hold to see the full original, or choose Compare original in the options menu.")
                Text("Tap a starred preview to try it. Open Looks to swipe through treatments. Select one to adjust its strength.")
                Text("Edit opens Light, Color and Crop. Drag the ruler, use − or + for one step or double-tap to reset a value. The chevron goes back.")
                Text("Review options include photo details, all looks and Reset all. Use Undo to reverse a change.")
                Text("The original keeps the whole file. Framed and edited copies are SDR JPEGs. Use Save Both to keep the source and your edit.")
            }
        }
        .navigationTitle("How to use Framer").navigationBarTitleDisplayMode(.inline)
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
