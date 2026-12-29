import SwiftUI

struct CameraSettings: View {
    @Bindable var model: CameraViewModel
    @Environment(\.dismiss) private var dismiss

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
                Section { Button("Reset Preferences", action: model.resetPreferences) }
            }
            .navigationTitle("Camera settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}
