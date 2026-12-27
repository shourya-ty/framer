import SwiftUI

struct PhotoReviewView: View {
    let photo: ReviewPhoto
    let busy: Bool
    let retake: () -> Void
    let save: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Text("REVIEW").font(.caption.bold()).tracking(3)
            Image(decorative: photo.preview, scale: 1)
                .resizable()
                .scaledToFit()
                .frame(maxHeight: .infinity)
                .accessibilityLabel("Captured photo")
            HStack {
                Button("Retake", action: retake).tint(.white)
                Spacer()
                if busy { ProgressView() }
                Button("Save", systemImage: "arrow.down.to.line", action: save)
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(.black)
                    .buttonBorderShape(.capsule)
            }
            .disabled(busy)
            .padding(.horizontal, 24)
        }
        .padding(.vertical, 16)
    }
}
