import Foundation

enum EditGroup: String, CaseIterable {
    case light = "Light", color = "Color", crop = "Crop"

    var controls: [EditControl] {
        switch self {
        case .light: [.exposure, .contrast, .highlights, .shadows, .blackPoint]
        case .color: [.warmth, .tint, .saturation, .vibrance]
        case .crop: [.straighten, .left, .right, .top, .bottom]
        }
    }
}

enum EditControl: String, CaseIterable, Sendable {
    case exposure = "Exposure", contrast = "Contrast", highlights = "Highlights", shadows = "Shadows"
    case blackPoint = "Black point", warmth = "Warmth", tint = "Tint", saturation = "Saturation", vibrance = "Vibrance"
    case straighten = "Straighten", left = "Left", right = "Right", top = "Top", bottom = "Bottom"

    var range: ClosedRange<Double> {
        switch self {
        case .exposure: -1...1
        case .straighten: -8...8
        case .left, .right, .top, .bottom: 0...40
        case .saturation: -100...40
        default: -50...50
        }
    }

    var step: Double {
        switch self {
        case .exposure: 0.05
        case .straighten: 0.1
        default: 1
        }
    }

    func display(_ value: Double) -> String {
        switch self {
        case .exposure: String(format: "%+.2f EV", value)
        case .straighten: String(format: "%+.1f°", value)
        case .left, .right, .top, .bottom: String(format: "%.1f%%", value)
        default: String(format: "%+.0f", value)
        }
    }
}

// Only deviations from the captured photograph are stored. Insets are percentages
// of the upright, straightened frame, independent of the raster resolution.
struct EditRecipe: Equatable, Sendable {
    private var values: [EditControl: Double] = [:]
    private var treatment: [EditControl: Double] = [:]
    private(set) var style: EditSuggestion.Goal?
    private(set) var amount = 1.0
    var isOriginal: Bool { EditControl.allCases.allSatisfy { self[$0] == 0 } }
    var hasOverrides: Bool { !values.isEmpty }

    var hasVisibleTreatment: Bool {
        amount >= 0.15 && treatment.contains { values[$0.key] == nil && $0.value != 0 }
    }

    func manualDelta(_ control: EditControl) -> Double? {
        values[control].map { $0 - treatment[control, default: 0] * amount }
    }

    // A manually touched control is absolute, including an explicit zero.
    // The other controls follow the selected style at its current strength.
    func selecting(_ idea: EditSuggestion?) -> Self {
        var next = self
        next.style = idea?.goal
        next.treatment = idea?.recipe.values ?? [:]
        next.amount = 1
        return next
    }

    mutating func setAmount(_ value: Double) {
        guard style != nil, value.isFinite else { return }
        amount = max(0, min(1, value))
    }

    subscript(_ control: EditControl) -> Double {
        get { values[control] ?? treatment[control, default: 0] * amount }
        set {
            guard newValue.isFinite else { return }
            let value = min(control.range.upperBound, max(control.range.lowerBound, newValue))
            values[control] = abs(value) < 0.0001 && style == nil ? nil : value
        }
    }

    var description: String {
        EditControl.allCases.filter { self[$0] != 0 }
            .map { "\($0.rawValue) \($0.display(self[$0]))" }.joined(separator: " · ")
    }

    var crop: CGRect {
        CGRect(
            x: self[.left] / 100, y: self[.top] / 100,
            width: (100 - self[.left] - self[.right]) / 100,
            height: (100 - self[.top] - self[.bottom]) / 100)
    }

    var radians: Double { self[.straighten] * .pi / 180 }

    // The rotated source and crop share their center. Inverse-rotate the
    // extreme corners of an aspect-preserving rectangle to solve the bounds.
    func outputRect(in size: CGSize) -> CGRect {
        let w = size.width, h = size.height
        let c = cos(radians), s = abs(sin(radians))
        let fit = min(w / (w * c + h * s), h / (h * c + w * s))
        let width = max(1, floor(w * fit + 1e-7))
        let height = max(1, floor(h * fit + 1e-7))
        let box = crop.pixels(in: CGSize(width: width, height: height))
        // Core Image places the origin at bottom left.
        return CGRect(
            x: ((w - width) / 2 + box.minX).rounded(),
            y: ((h - height) / 2 + height - box.maxY).rounded(),
            width: max(1, box.width.rounded()), height: max(1, box.height.rounded()))
    }
}

struct EditHistory {
    private(set) var current = EditRecipe()
    private var past: [EditRecipe] = []
    private var future: [EditRecipe] = []
    private var start: EditRecipe?
    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }

    mutating func beginDrag() { if start == nil { start = current } }

    mutating func adjust(_ control: EditControl, to value: Double) {
        var next = current
        next[control] = value
        if start == nil { apply(next) } else { current = next }
    }

    mutating func intensity(_ amount: Double) {
        var next = current
        next.setAmount(amount)
        if start == nil { apply(next) } else { current = next }
    }

    mutating func endDrag() {
        guard let start else { return }
        self.start = nil
        let end = current
        current = start
        apply(end)
    }

    mutating func apply(_ recipe: EditRecipe) {
        endDrag()
        guard recipe != current else { return }
        past.append(current)
        if past.count > 40 { past.removeFirst() }
        current = recipe
        future.removeAll()
    }

    mutating func undo() {
        endDrag()
        guard let previous = past.popLast() else { return }
        future.append(current)
        current = previous
    }

    mutating func redo() {
        endDrag()
        guard let next = future.popLast() else { return }
        past.append(current)
        current = next
    }

    mutating func reset() { apply(EditRecipe()) }
}
