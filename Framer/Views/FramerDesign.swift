import SwiftUI

extension Color {
    static let signal = Color(red: 197 / 255, green: 248 / 255, blue: 121 / 255)
    static let darkroom = Color(white: 0.063)
    static let paper = Color(white: 0.96)
    static let quiet = Color(uiColor: UIColor { traits in
        UIColor(white: traits.accessibilityContrast == .high ? 0.91 : 0.70, alpha: 1)
    })
}

enum Studio {
    static let gutter: CGFloat = 16
    static let touch: CGFloat = 44
    static let gap: CGFloat = 8
    static let panelRadius: CGFloat = 14
    static let dialValue = Font.headline.monospacedDigit()
    static let cue = Font.subheadline.weight(.semibold)
    static let caption = Font.caption.weight(.medium)
    static let value = Font.subheadline.monospacedDigit().weight(.semibold)
    static let feedback = SensoryFeedback.impact(weight: .light)
    static let overPhoto = Color(uiColor: UIColor { traits in
        UIColor(white: 0, alpha: traits.accessibilityContrast == .high ? 1 : 0.77)
    })
    static func motion(_ reduced: Bool) -> Animation? { reduced ? nil : .easeOut(duration: 0.16) }
}

struct ToolIcon: View {
    let name: String
    var active = false
    var floating = false

    var body: some View {
        Image(systemName: name)
            .font(.body.weight(.medium))
            .foregroundStyle(active ? Color.signal : .paper)
            .frame(width: Studio.touch, height: Studio.touch)
            .background {
                if floating { Circle().fill(Studio.overPhoto).padding(4) }
            }
            .contentShape(Rectangle())
    }
}

struct StudioAction: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Studio.cue).lineLimit(1).minimumScaleFactor(0.8)
            .padding(.horizontal, 13).frame(minHeight: 36)
            .foregroundStyle(.black)
            .background(Color.signal, in: RoundedRectangle(cornerRadius: 11))
            .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.75 : 1)
            .frame(minHeight: Studio.touch)
            .contentShape(Rectangle())
    }
}

struct SectionTitle: View {
    let title: String
    let selected: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        Text(title).font(Studio.cue)
            .lineLimit(1).minimumScaleFactor(0.72)
            .foregroundStyle(selected ? Color.signal : .quiet)
            .frame(maxWidth: .infinity, minHeight: Studio.touch)
            .overlay(alignment: .bottom) {
                if selected { Capsule().fill(Color.signal).frame(width: 18, height: 2).padding(.bottom, 3) }
            }
            .animation(Studio.motion(reduced), value: selected)
            .contentShape(Rectangle())
    }
}

struct FrameCorners: Shape {
    var length: CGFloat = 13
    func path(in rect: CGRect) -> Path {
        let span = min(length, rect.width / 4, rect.height / 4)
        var path = Path()
        for x in [rect.minX, rect.maxX] {
            for y in [rect.minY, rect.maxY] {
                path.move(to: CGPoint(x: x + (x < rect.midX ? span : -span), y: y))
                path.addLine(to: CGPoint(x: x, y: y))
                path.addLine(to: CGPoint(x: x, y: y + (y < rect.midY ? span : -span)))
            }
        }
        return path
    }
}

struct FrameMarks: View {
    let color: Color
    var length: CGFloat = 13
    var weight: CGFloat = 1.6
    var body: some View {
        let shape = FrameCorners(length: length)
        shape.stroke(.black.opacity(0.62), style: StrokeStyle(lineWidth: weight + 1.5, lineCap: .round))
            .overlay(shape.stroke(color, style: StrokeStyle(lineWidth: weight, lineCap: .round)))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

extension CameraMode {
    var instruction: String {
        switch self {
        case .photo: "Frame and shoot without guidance."
        case .coach: "Frame your shot. Tap a tip to see why."
        case .guide: "Pause to find a frame, then follow the arrow."
        }
    }

    func swiped(_ offset: CGSize) -> Self {
        let modes = Self.allCases
        guard abs(offset.width) >= 32, abs(offset.width) > abs(offset.height) * 1.6,
              let index = modes.firstIndex(of: self) else { return self }
        let next = index + (offset.width < 0 ? 1 : -1)
        return modes.indices.contains(next) ? modes[next] : self
    }
}

// Fixture names are launch arguments, never preferences. A static image
// cannot send real shutter, exposure, focus or camera-switch commands.
enum StudioFixture {
    static let name: String = {
        #if DEBUG && targetEnvironment(simulator)
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-FramerScene"), i + 1 < args.count { return args[i + 1] }
        #endif
        return ""
    }()
    static let format: PhotoAspect? = {
        #if DEBUG && targetEnvironment(simulator)
        let args = ProcessInfo.processInfo.arguments
        if name == "photo", let i = args.firstIndex(of: "-FramerFormat"), i + 1 < args.count {
            return PhotoAspect(rawValue: args[i + 1])
        }
        #endif
        return nil
    }()
    #if DEBUG && targetEnvironment(simulator)
    static var controls: CameraControls {
        var sample = CameraControls()
        sample.scale = ZoomScale(bounds: 1...16, switchFactors: [2, 6], wideIndex: 1, nativeCrops: [4])
        let args = ProcessInfo.processInfo.arguments
        if let index = args.firstIndex(of: "-FramerZoom"), index + 1 < args.count,
           let value = Double(args[index + 1]) {
            sample.zoom = sample.scale.hardware(forDisplayed: value)
        } else { sample.zoom = sample.scale.wide }
        sample.canSwitch = true
        sample.flashModes = [.off, .auto, .on]
        sample.exposure = -2...2
        return sample
    }
    #endif

    static var showDial: Bool {
        #if DEBUG && targetEnvironment(simulator)
        camera && ProcessInfo.processInfo.arguments.contains("-FramerDial")
        #else
        false
        #endif
    }

    static let camera: Bool = {
        ["photo", "coach", "strong", "search", "guide", "align", "ready", "target", "settings", "about", "welcome", "exposure"].contains(name)
    }()
}
