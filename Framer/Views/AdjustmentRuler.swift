import SwiftUI

enum ReviewSection: String, CaseIterable {
    case looks = "Looks", adjust = "Adjust", crop = "Crop"
}

struct EditingWorkspace {
    var section = ReviewSection.looks
    private(set) var group = EditGroup.light
    private var chosen: [EditGroup: EditControl] = [:]
    var compare = false

    var currentGroup: EditGroup { section == .crop ? .crop : group }
    var control: EditControl { chosen[currentGroup] ?? currentGroup.controls[0] }

    mutating func open(_ section: ReviewSection) {
        self.section = section
        compare = false
    }

    mutating func select(_ group: EditGroup) {
        if group == .crop { open(.crop); return }
        open(.adjust)
        self.group = group
    }

    mutating func select(_ control: EditControl) {
        guard currentGroup.controls.contains(control) else { return }
        chosen[currentGroup] = control
        compare = false
    }

    var isManual: Bool { section != .looks }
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

struct AdjustmentPanel: View {
    let editor: PhotoEditor
    @Binding var workspace: EditingWorkspace
    let haptics: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let control = workspace.control
        let value = editor.history.current[control]
        VStack(spacing: 1) {
            HStack(spacing: 12) {
                if workspace.section == .adjust {
                    ForEach([EditGroup.light, .color], id: \.self) { group in
                        Button { workspace.select(group) } label: {
                            SectionTitle(title: group.rawValue, selected: workspace.group == group)
                        }
                        .accessibilityAddTraits(group == workspace.group ? .isSelected : [])
                    }
                } else {
                    Label("Crop & straighten", systemImage: "crop.rotate")
                        .font(Studio.cue).lineLimit(1).minimumScaleFactor(0.7)
                }
                Spacer(minLength: 0)
                Button { editor.history.reset() } label: {
                    Text("Reset all").font(.footnote).frame(minHeight: Studio.touch).contentShape(Rectangle())
                }
                    .disabled(editor.history.current == EditRecipe())
            }
            .padding(.horizontal, Studio.gutter)
            HStack(spacing: 0) {
                ForEach(workspace.currentGroup.controls, id: \.self) { item in
                    let selected = control == item
                    let changed = editor.history.current[item] != 0
                    Button { workspace.select(item) } label: {
                        ToolIcon(name: item.symbol, active: selected)
                            .background { if selected { Circle().fill(.white.opacity(0.12)).padding(3) } }
                            .overlay(alignment: .bottom) {
                                if changed { Circle().fill(Color.paper).frame(width: 4, height: 4) }
                            }
                            .frame(maxWidth: .infinity)
                    }
                    .accessibilityLabel(item.rawValue)
                    .accessibilityValue(item.spokenValue(editor.history.current[item]))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }.padding(.horizontal, Studio.gutter)
            HStack(spacing: 10) {
                Menu {
                    ForEach(workspace.currentGroup.controls, id: \.self) { item in
                        Button(item.rawValue) { workspace.select(item) }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(control.rawValue)
                        Image(systemName: "chevron.down").font(.caption2)
                    }.font(Studio.cue).frame(minHeight: Studio.touch)
                }
                Button { editor.history.adjust(control, to: 0) } label: {
                    Text(control.display(value))
                        .frame(minWidth: 44, minHeight: 44).font(Studio.value).foregroundStyle(Color.signal)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Reset \(control.rawValue)")
                .accessibilityValue(control.spokenValue(value))
            }.lineLimit(1).minimumScaleFactor(0.75)
            AdjustmentRuler(title: control.rawValue, scale: RulerScale(range: control.range, step: control.step),
                            value: value, display: control.spokenValue(value), haptics: haptics,
                            edit: { editor.history.adjust(control, to: $0) }, history: editor.trackDrag)
                .id(control)
        }
        .buttonStyle(.plain)
        .animation(Studio.motion(reduced), value: control)
    }
}
