import SwiftUI

struct CameraSettings: View {
    @Bindable var model: CameraViewModel
    @Environment(\.dismiss) private var dismiss
    #if DEBUG && targetEnvironment(simulator)
    @State private var about = StudioFixture.name == "about"
    @State private var performance = ProcessInfo.processInfo.arguments.contains("-FramerPerformance")
    #endif

    @State private var confirmingReset = false

    var body: some View {
        let taste = model.personalization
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
                    case .quick: Text("Save the full original and keep shooting. Tap the thumbnail to save your chosen frame separately.")
                    case .review: Text("Review each shot before saving. The original keeps the full view.")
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
                Section {
                    Toggle("Personalize Guide and Looks", isOn: Binding(
                        get: { taste.enabled }, set: taste.setEnabled))
                    if taste.enabled {
                        NavigationLink("Learned preferences") {
                            List {
                                let lines = taste.profile.summary
                                if lines.isEmpty {
                                    Text("As you save more photos, consistent choices will appear here.")
                                } else {
                                    ForEach(lines, id: \.self) { Text($0) }
                                }
                            }
                            .navigationTitle("Learned preferences")
                            .navigationBarTitleDisplayMode(.inline)
                        }
                    }
                    Button("Reset learned preferences", role: .destructive) { confirmingReset = true }
                        .confirmationDialog("Erase learned preferences and turn off personalization?",
                                            isPresented: $confirmingReset, titleVisibility: .visible) {
                            Button("Erase and turn off", role: .destructive) { taste.reset() }
                        }
                    if let error = taste.error { Text(error).foregroundStyle(.secondary) }
                } header: { Text("Personalization") } footer: {
                    Text("Learn from Guide frames and edits you choose to save. Only summaries stay on this iPhone. Turning this off pauses learning and keeps your preferences.")
                }
                Section("General") {
                    NavigationLink("How to use Framer") { CameraHelp() }
                    NavigationLink("About Framer") { AboutFramer() }
                    #if DEBUG
                    NavigationLink("Performance") { PerformanceDiagnostics(model: model) }
                    #endif
                    Button("Reset Preferences", action: model.resetPreferences)
                }
            }
            .tint(.signal)
            #if DEBUG && targetEnvironment(simulator)
            .navigationDestination(isPresented: $about) { AboutFramer() }
            .navigationDestination(isPresented: $performance) { PerformanceDiagnostics(model: model) }
            #endif
            .navigationTitle("Camera settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}

private struct AboutFramer: View {
    private var version: String {
        let info = Bundle.main.infoDictionary
        let release = info?["CFBundleShortVersionString"] as? String ?? "–"
        let build = info?["CFBundleVersion"] as? String ?? "–"
        return "Version \(release)  ·  Build \(build)"
    }

    var body: some View {
        List {
            VStack(spacing: Studio.gap) {
                Image("FramerMark").resizable().frame(width: 88, height: 88)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .accessibilityHidden(true)
                Text("Framer").font(.title.bold()).accessibilityAddTraits(.isHeader)
                Text(version).font(.subheadline.monospacedDigit()).foregroundStyle(Color.quiet)
                Text("Explore a scene, line up a frame and refine the photo after you shoot.")
                    .font(.body).padding(.top, Studio.gap)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity).padding(.vertical, Studio.gap)
            .listRowBackground(Color.clear)
            Section("Privacy") {
                Text("Framer analyzes and edits photos on this iPhone. It never records live frames or uploads your photos.")
                Text("Saving only requires permission to add to Photos. The picker shares just the photo you choose. Photos may download it from iCloud.")
                Text("Keep Framer open until saving finishes. Pending shots and your most recent saved photo stay in memory.")
                Text("The camera can stay active for up to three seconds in Review for a quick retake. Leaving the app stops it.")
            }
        }
        .navigationTitle("About Framer")
        .navigationBarTitleDisplayMode(.inline)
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
                Text("Tap a zoom preset, pinch the viewfinder or slide across the zoom numbers. Hold a number to open the dial. Slide left to zoom in and right to zoom out. Dots mark lens positions.")
                Text("Hold a detected subject in Coach to track its framing. This leaves camera focus independent. Tap a tip to learn why.")
                Text("In Guide, tap the reference to enlarge it. Follow the arrow, tap a suggested zoom or skip the frame. You can shoot at any time.")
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
