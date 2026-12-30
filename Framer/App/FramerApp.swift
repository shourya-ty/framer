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

extension Color {
    static let signal = Color(red: 0.79, green: 0.98, blue: 0.48)
}
