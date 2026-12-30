import SwiftUI

struct CapturePrompt: View {
    let proposal: CaptureProposal
    let model: CameraViewModel
    @State private var explaining = false

    var body: some View {
        HStack(spacing: 4) {
            if let target = model.target {
                Image(decorative: target.item.preview, scale: 1)
                    .resizable().scaledToFit().frame(width: 38, height: 52)
            }
            Button {
                explaining = true
            } label: {
                HStack(spacing: 4) {
                    Text(proposal.title).font(Studio.cue).lineLimit(2).minimumScaleFactor(0.74)
                    Image(systemName: "info.circle").font(.caption).foregroundStyle(.secondary)
                }.frame(minHeight: 44)
            }
            .multilineTextAlignment(.leading)
            .accessibilityHint("Why this setting")
            Spacer(minLength: 0)
            Button(action: { model.applySuggestion(proposal) }) {
                Text(proposal.action).monospacedDigit()
            }
            .buttonStyle(StudioAction())
            .accessibilityHint("Preview on the camera. Tap Undo to restore the previous setting.")
            Button(action: model.keepSettings) {
                ToolIcon(name: "xmark")
            }.accessibilityLabel("Keep current settings")
        }
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .disabled(model.busy)
        .onChange(of: explaining) { model.explaining = explaining }
        .onDisappear { model.explaining = false }
        .sheet(isPresented: $explaining) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(proposal.reason)
                        Text(proposal.tradeoff)
                        Text(
                            "Apply to preview the change in the viewfinder. Undo restores the previous setting. You can also shoot with your current settings."
                        )
                        .foregroundStyle(.secondary)
                    }.padding().frame(maxWidth: .infinity, alignment: .leading)
                }
                .foregroundStyle(.primary).multilineTextAlignment(.leading).font(.body)
                .navigationTitle(proposal.title).navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { explaining = false } }
            }.presentationDetents([.medium, .large])
        }
    }
}
