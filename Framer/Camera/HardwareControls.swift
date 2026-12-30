import AVFoundation
import AVKit
import SwiftUI

// UIInteraction also covers iOS 17.2–17.7, before the SwiftUI modifier.
struct HardwareShutter: UIViewRepresentable {
    let enabled: Bool
    let press: () -> Void

    func makeUIView(context: Context) -> UIView {
        let host = UIView()
        if #available(iOS 17.2, *) {
            let action = press
            let interaction = AVCaptureEventInteraction { event in
                if event.phase == .ended { action() }
            }
            interaction.isEnabled = enabled
            host.addInteraction(interaction)
        }
        return host
    }

    func updateUIView(_ view: UIView, context: Context) {
        if #available(iOS 17.2, *) {
            (view.interactions.first as? AVCaptureEventInteraction)?.isEnabled = enabled
        }
    }
}

final class HardwareControls: NSObject, Sendable {
    let readiness: AsyncStream<Bool>
    private let ready: AsyncStream<Bool>.Continuation
    let fullscreen: AsyncStream<Bool>
    private let changes: AsyncStream<Bool>.Continuation

    override init() {
        (readiness, ready) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        (fullscreen, changes) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }
}

extension HardwareControls: AVCapturePhotoOutputReadinessCoordinatorDelegate {
    func readinessCoordinator(_ coordinator: AVCapturePhotoOutputReadinessCoordinator,
                              captureReadinessDidChange captureReadiness: AVCapturePhotoOutput.CaptureReadiness) {
        publish(captureReadiness)
    }

    func publish(_ captureReadiness: AVCapturePhotoOutput.CaptureReadiness) {
        ready.yield(captureReadiness == .ready)
    }
}

@available(iOS 18, *)
extension HardwareControls: AVCaptureSessionControlsDelegate {
    func sessionControlsDidBecomeActive(_ session: AVCaptureSession) {}
    func sessionControlsWillEnterFullscreenAppearance(_ session: AVCaptureSession) { changes.yield(true) }
    func sessionControlsWillExitFullscreenAppearance(_ session: AVCaptureSession) { changes.yield(false) }
    func sessionControlsDidBecomeInactive(_ session: AVCaptureSession) { changes.yield(false) }
}
