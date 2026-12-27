import AVFoundation
import SwiftUI

struct CameraPreviewView: UIViewRepresentable {
    let preview: AVCaptureVideoPreviewLayer

    final class Host: UIView {
        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.sublayers?.first?.frame = bounds
            CATransaction.commit()
        }
    }

    func makeUIView(context: Context) -> Host {
        let view = Host()
        view.layer.addSublayer(preview)
        return view
    }

    func updateUIView(_ uiView: Host, context: Context) {}
}
