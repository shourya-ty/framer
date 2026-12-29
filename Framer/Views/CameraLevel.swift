import SwiftUI
import CoreMotion

// Independent of scene analysis. A level is useful in Photo and in scenes
// without a visible horizon. Suppress it near flat or under acceleration.
struct CameraLevel: View {
    let orientation: CameraOrientation
    @State private var angle: Double?

    static func roll(x: Double, y: Double, z: Double, orientation: CameraOrientation) -> Double? {
        guard (0.88...1.12).contains(x*x + y*y + z*z), hypot(x, y) > 0.45 else { return nil }
        let radians = switch orientation {
        case .portrait: atan2(x, -y)
        case .landscapeLeft: atan2(y, x)
        case .landscapeRight: atan2(-y, -x)
        }
        let degrees = radians * 180 / .pi
        return abs(degrees) <= 25 ? degrees : nil
    }

    var body: some View {
        ZStack {
            if let angle {
                HStack(spacing: 80) {
                    Capsule().frame(width: 16, height: 2)
                    Capsule().frame(width: 16, height: 2)
                }
                Capsule().fill(abs(angle) <= 1 ? Color.signal : .white)
                    .frame(width: 76, height: 2)
                    .rotationEffect(.degrees(-angle))
            }
        }
        .shadow(radius: 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .task(id: orientation) {
            angle = nil
            let motion = CMMotionManager()
            guard motion.isAccelerometerAvailable else { return }
            motion.accelerometerUpdateInterval = 0.1
            motion.startAccelerometerUpdates()
            defer { motion.stopAccelerometerUpdates() }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                guard let a = motion.accelerometerData?.acceleration,
                      let sample = Self.roll(x: a.x, y: a.y, z: a.z, orientation: orientation)
                else { angle = nil; continue }
                angle = 0.55 * sample + 0.45 * (angle ?? sample)
            }
        }
    }
}
