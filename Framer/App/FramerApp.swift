import SwiftUI

@main
struct FramerApp: App {
    init() { CameraPerformance.beginLaunch() }

    var body: some Scene {
        WindowGroup {
            CameraView()
                .preferredColorScheme(.dark)
                .tint(.signal)
        }
    }
}
