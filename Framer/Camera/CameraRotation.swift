import AVFoundation
import SwiftUI

extension SensorAngles {
    init(device: AVCaptureDevice, photoOutput: AVCapturePhotoOutput) {
        if #available(iOS 27, *) {
            let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
            self.init(portrait: Int(coordinator.videoRotationAngleRelative(toDeviceOrientation: .portrait)),
                      left: Int(coordinator.videoRotationAngleRelative(toDeviceOrientation: .landscapeLeft)),
                      right: Int(coordinator.videoRotationAngleRelative(toDeviceOrientation: .landscapeRight)))
        } else if device.position == .front {
            // Earlier iPhone cameras face the opposite direction. Center Stage
            // sensors mount in portrait and expose compensation on iOS 26.
            if #available(iOS 26, *), photoOutput.isCameraSensorOrientationCompensationSupported {
                self.init(portrait: 0, left: 270, right: 90)
            } else {
                self.init(portrait: 90, left: 0, right: 180)
            }
        } else {
            self.init()
        }
    }
}

extension CameraGeometry {
    func apply(to connection: AVCaptureConnection?) -> Bool {
        let angle = CGFloat(degrees)
        guard let connection, connection.isVideoRotationAngleSupported(angle),
              !mirrored || connection.isVideoMirroringSupported else { return false }
        if connection.isVideoMirroringSupported {
            if connection.automaticallyAdjustsVideoMirroring { connection.automaticallyAdjustsVideoMirroring = false }
            if connection.isVideoMirrored != mirrored { connection.isVideoMirrored = mirrored }
        }
        if connection.videoRotationAngle != angle { connection.videoRotationAngle = angle }
        return true
    }
}

extension CameraOrientation {
    init?(_ value: UIInterfaceOrientation) {
        switch value {
        case .portrait: self = .portrait
        case .landscapeLeft: self = .landscapeLeft
        case .landscapeRight: self = .landscapeRight
        default: return nil
        }
    }
}

// Observe this window, including 180° turns that don't resize the view.
// UIKit filters physical movement and honors the system orientation lock.
struct OrientationReader: UIViewControllerRepresentable {
    let changed: (CameraOrientation) -> Void

    final class Reader: UIViewController {
        var changed: ((CameraOrientation) -> Void)?
        private var last: CameraOrientation?

        #if DEBUG && targetEnvironment(simulator)
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            let args = ProcessInfo.processInfo.arguments
            let orientation: UIInterfaceOrientationMask
            if args.contains("-FramerLeft") { orientation = .landscapeLeft }
            else if args.contains("-FramerRight") { orientation = .landscapeRight }
            else if args.contains("-FramerPortrait") { orientation = .portrait }
            else { return }
            view.window?.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: orientation))
        }
        #endif

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            report()
        }

        override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
            super.viewWillTransition(to: size, with: coordinator)
            coordinator.animate(alongsideTransition: { _ in self.report() }, completion: { _ in self.report() })
        }

        private func report() {
            guard let scene = view.window?.windowScene else { return }
            let direction: UIInterfaceOrientation
            if #available(iOS 26, *) { direction = scene.effectiveGeometry.interfaceOrientation }
            else { direction = scene.interfaceOrientation }
            guard let value = CameraOrientation(direction), value != last else { return }
            last = value
            Task { @MainActor in
                if self.last == value { self.changed?(value) }
            }
        }
    }

    func makeUIViewController(context: Context) -> Reader {
        let reader = Reader()
        reader.changed = changed
        return reader
    }

    func updateUIViewController(_ reader: Reader, context: Context) { reader.changed = changed }
}
