import SwiftUI

// A tap waits for the hold recognizer to fail. A two-finger pinch never
// selects a subject or changes the camera's focus point.
struct ViewfinderGestures: UIViewRepresentable {
    let model: CameraViewModel
    let focus: (CGPoint) -> Void
    let pinchBegan: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        let target = context.coordinator
        let tap = UITapGestureRecognizer(target: target, action: #selector(Coordinator.tap))
        let hold = UILongPressGestureRecognizer(target: target, action: #selector(Coordinator.hold))
        hold.minimumPressDuration = 0.38
        let pinch = UIPinchGestureRecognizer(target: target, action: #selector(Coordinator.pinch))
        tap.require(toFail: hold)
        view.addGestureRecognizer(tap)
        view.addGestureRecognizer(hold)
        view.addGestureRecognizer(pinch)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { context.coordinator.parent = self }

    @MainActor
    final class Coordinator: NSObject {
        var parent: ViewfinderGestures
        private var zoomStart = 1.0

        init(_ parent: ViewfinderGestures) { self.parent = parent }

        @objc func tap(_ sender: UITapGestureRecognizer) {
            guard parent.model.status == .running else { return }
            parent.focus(sender.location(in: sender.view))
        }

        @objc func hold(_ sender: UILongPressGestureRecognizer) {
            let model = parent.model
            guard model.coaching, let view = sender.view else { return }
            switch sender.state {
            case .began:
                model.selecting = true
            case .ended:
                defer { model.selecting = false }
                let p = sender.location(in: view)
                guard model.selecting, view.bounds.contains(p) else { return }
                model.lockSubject(at: CGPoint(x: p.x / view.bounds.width, y: p.y / view.bounds.height))
            case .cancelled, .failed:
                model.selecting = false
            default: break
            }
        }

        @objc func pinch(_ sender: UIPinchGestureRecognizer) {
            let model = parent.model
            guard model.status == .running || (model.testing && StudioFixture.camera),
                  model.countdown == nil, !model.busy else { return }
            if sender.state == .began {
                parent.pinchBegan()
                zoomStart = model.controls.zoom
            }
            if sender.state == .changed || sender.state == .ended {
                model.zoom(to: zoomStart * sender.scale, ramp: false)
            }
        }
    }
}
