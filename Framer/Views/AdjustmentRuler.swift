import SwiftUI

enum ReviewSection: Equatable {
    case review, looks, tools, adjustment(EditGroup)
}

struct EditingWorkspace {
    private(set) var section = ReviewSection.review
    private var chosen: [EditGroup: EditControl] = [:]
    var compare = false
    var immersive = false

    var currentGroup: EditGroup? {
        if case let .adjustment(group) = section { return group }
        return nil
    }

    var control: EditControl? {
        guard let group = currentGroup else { return nil }
        return chosen[group] ?? group.controls.first
    }

    mutating func open(_ section: ReviewSection) {
        self.section = section
        compare = false
    }

    mutating func select(_ control: EditControl) {
        guard let group = currentGroup, group.controls.contains(control) else { return }
        chosen[group] = control
        compare = false
    }

    mutating func back() {
        if immersive { immersive = false }
        else if compare { compare = false }
        else { open(currentGroup == nil ? .review : .tools) }
    }
}

struct RulerScale {
    let range: ClosedRange<Double>
    let step: Double
    let neutral: Double
    let spacing: CGFloat

    init(range: ClosedRange<Double>, step: Double, neutral: Double = 0) {
        self.range = range
        self.step = step
        self.neutral = neutral
        spacing = range.upperBound - range.lowerBound <= step * 50 ? 12 : 7
    }

    func moved(from start: Double, translation: CGFloat) -> Double {
        let ticks = (start / step - translation / spacing).rounded()
        return min(range.upperBound, max(range.lowerBound, ticks * step))
    }

    func crossedNeutral(from prior: Double, to next: Double) -> Bool {
        (prior < neutral && next >= neutral) || (prior > neutral && next <= neutral)
    }
}

struct AdjustmentRuler: View {
    let title: String
    let scale: RulerScale
    let value: Double
    let display: String
    let haptics: Bool
    let edit: (Double) -> Void
    let history: (Bool) -> Void
    @State private var start: Double?
    @State private var feedback = 0
    @GestureState private var dragging = false
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 0) {
            nudge(-1)
            Canvas { context, size in
                let middle = size.width / 2
                let radius = Int(ceil(middle / scale.spacing)) + 1
                let center = Int((value / scale.step).rounded())
                for tick in (center - radius)...(center + radius) {
                    let mark = Double(tick) * scale.step
                    guard scale.range.contains(mark) else { continue }
                    let x = middle + (mark - value) / scale.step * scale.spacing
                    let major = tick.isMultiple(of: 5)
                    let height: CGFloat = major ? 19 : 9
                    let shade = major || contrast == .increased ? 0.85 : 0.48
                    context.fill(Path(CGRect(x: x - 0.6, y: 24 - height / 2, width: 1.2, height: height)),
                                 with: .color(Color(white: shade)))
                    if abs(mark - scale.neutral) < scale.step * 0.01 {
                        context.fill(Path(ellipseIn: CGRect(x: x - 2, y: 3, width: 4, height: 4)), with: .color(.white))
                    }
                }
                context.fill(Path(roundedRect: CGRect(x: middle - 1.25, y: 9, width: 2.5, height: 30), cornerRadius: 1),
                             with: .color(.signal))
            }
            .frame(height: 46)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 2)
                .updating($dragging) { _, flag, _ in flag = true }
                .onChanged { drag in
                    if start == nil {
                        start = value
                        history(true)
                    }
                    change(scale.moved(from: start ?? value, translation: drag.translation.width))
                }
                .onEnded { _ in finish() })
            .onChange(of: dragging) { if !dragging { finish() } }
            .onDisappear { finish() }
            .onTapGesture(count: 2) { change(scale.neutral) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue(display)
            .accessibilityHint("Swipe up or down to adjust one step.")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: step(1)
                case .decrement: step(-1)
                @unknown default: break
                }
            }
            .accessibilityAction(named: "Reset \(title)") { change(scale.neutral) }
            nudge(1)
        }
        .sensoryFeedback(.selection, trigger: feedback) { _, _ in haptics }
    }

    private func nudge(_ direction: CGFloat) -> some View {
        Button { step(direction) } label: {
            ToolIcon(name: direction > 0 ? "plus" : "minus")
        }
        .accessibilityLabel((direction > 0 ? "Increase " : "Decrease ") + title)
        .accessibilityValue(display)
        .disabled(direction > 0 ? value >= scale.range.upperBound : value <= scale.range.lowerBound)
    }

    private func step(_ direction: CGFloat) {
        change(scale.moved(from: value, translation: -direction * scale.spacing))
    }

    private func change(_ next: Double) {
        guard next != value else { return }
        if scale.crossedNeutral(from: value, to: next) { feedback += 1 }
        edit(next)
    }

    private func finish() {
        guard start != nil else { return }
        start = nil
        history(false)
    }
}

extension EditControl {
    func spokenValue(_ value: Double) -> String {
        display(value) + (value == 0 ? ", neutral" : ", modified")
    }
}

private extension EditControl {
    var symbol: String {
        switch self {
        case .exposure: "plusminus"
        case .contrast: "circle.lefthalf.filled"
        case .highlights: "sun.max"
        case .shadows: "moon"
        case .blackPoint: "circle.inset.filled"
        case .warmth: "thermometer.medium"
        case .tint: "drop"
        case .saturation: "circle.righthalf.filled"
        case .vibrance: "paintpalette"
        case .straighten: "level"
        case .left: "rectangle.lefthalf.inset.filled"
        case .right: "rectangle.righthalf.inset.filled"
        case .top: "rectangle.tophalf.inset.filled"
        case .bottom: "rectangle.bottomhalf.inset.filled"
        }
    }
}

struct ReviewTool: View {
    let title: String
    let symbol: String
    var changed = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.title3.weight(.medium))
                    .overlay(alignment: .topTrailing) {
                        if changed { Circle().fill(Color.signal).frame(width: 5, height: 5).offset(x: 7) }
                    }
                Text(title).font(Studio.caption).lineLimit(1).minimumScaleFactor(0.72)
            }
            .frame(maxWidth: .infinity, minHeight: 58)
            .contentShape(Rectangle())
        }
        .accessibilityValue(changed ? "Modified" : "")
    }
}

struct AdjustmentPanel: View {
    let editor: PhotoEditor
    @Binding var workspace: EditingWorkspace
    let haptics: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        if let group = workspace.currentGroup, let control = workspace.control {
            let value = editor.history.current[control]
            VStack(spacing: 2) {
                HStack(spacing: 0) {
                    back
                    ForEach(group.controls, id: \.self) { item in
                        Button { workspace.select(item) } label: {
                            ToolIcon(name: item.symbol, active: item == control)
                                .background {
                                    if item == control { Circle().fill(.white.opacity(0.12)).padding(3) }
                                }
                                .overlay(alignment: .bottom) {
                                    if editor.history.current[item] != 0 {
                                        Circle().fill(Color.paper).frame(width: 4, height: 4)
                                    }
                                }
                                .frame(maxWidth: .infinity)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel(item.rawValue)
                        .accessibilityValue(item.spokenValue(editor.history.current[item]))
                        .accessibilityAddTraits(item == control ? .isSelected : [])
                    }
                }
                HStack(spacing: 10) {
                    Text(control.rawValue).font(Studio.cue)
                    Button { editor.history.adjust(control, to: 0) } label: {
                        Text(control.display(value)).font(Studio.value).foregroundStyle(Color.signal)
                            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Reset \(control.rawValue)")
                    .accessibilityValue(control.spokenValue(value))
                }
                .lineLimit(1).minimumScaleFactor(0.75)
                AdjustmentRuler(title: control.rawValue, scale: RulerScale(range: control.range, step: control.step),
                                value: value, display: control.spokenValue(value), haptics: haptics,
                                edit: { editor.history.adjust(control, to: $0) }, history: editor.trackDrag)
                    .id(control)
            }
            .padding(.horizontal, 8)
            .animation(Studio.motion(reduced), value: control)
        } else {
            HStack(spacing: 0) {
                back
                ForEach(EditGroup.allCases, id: \.self) { group in
                    ReviewTool(title: group.rawValue, symbol: group == .light ? "sun.max" :
                                group == .color ? "paintpalette" : "crop",
                               changed: group.controls.contains { editor.history.current[$0] != 0 }) {
                        workspace.open(.adjustment(group))
                    }
                }
            }
            .padding(.horizontal, 8)
        }
    }

    private var back: some View {
        Button { workspace.back() } label: { ToolIcon(name: "chevron.left") }
            .accessibilityLabel(workspace.currentGroup == nil ? "Back to review" : "Back to tools")
    }
}
