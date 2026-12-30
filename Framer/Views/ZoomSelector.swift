import SwiftUI

struct ZoomSelector: View {
    let model: CameraViewModel
    let floating: Bool
    let atTop: Bool
    let reserve: CGFloat
    @Binding var expanded: Bool
    @Binding var bounds: CGRect
    @Environment(\.verticalSizeClass) private var verticalSize
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var interaction = 0
    @State private var dragging = false
    @State private var crossing = 0

    private var scale: ZoomScale { model.controls.scale }
    private var value: Double { model.controls.zoom }
    private var dial: ZoomDial { ZoomDial(scale: scale) }

    var body: some View {
        GeometryReader { proxy in
            let available = max(1, proxy.size.width - reserve)
            let positions = scale.presets
            let between = !positions.contains { abs(scale.displayed($0) - scale.displayed(value)) < 0.005 }
            let inline = between && available >= CGFloat(positions.count + 1) * Studio.touch + 12
            let stops = inline ? ([value] + positions).sorted() : positions
            let width = min(available, CGFloat(stops.count) * Studio.touch + (inline ? 16 : 0))
            let diameter = max(1, min(370, proxy.size.width - 8))
            let compact = floating && verticalSize == .compact
            let height: CGFloat = compact ? 56 : 86
            let midpoint = min(proxy.size.width / 2, proxy.size.width - reserve - width / 2)
            ZStack {
                if expanded {
                    GraduatedRuler(scale: scale, value: value, compact: compact)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Precision zoom")
                        .accessibilityValue(label(value))
                        .accessibilityHint("Swipe up or down to zoom. Double-tap to close.")
                        .accessibilityAdjustableAction(adjust)
                        .accessibilityAction { close() }
                        .accessibilityAction(.escape) { close() }
                        .transition(.opacity.combined(with: reduced ? .identity : .scale(scale: 0.92, anchor: .bottom)))
                } else {
                    HStack(spacing: 0) {
                        ForEach(stops, id: \.self) { factor in
                            let selected = abs(scale.displayed(factor) - scale.displayed(value)) < 0.005
                            Text(label(factor))
                                .font(.footnote.weight(selected ? .semibold : .medium).monospacedDigit())
                                .lineLimit(1).minimumScaleFactor(0.72)
                                .foregroundStyle(selected ? Color.signal : .paper)
                                .frame(maxWidth: .infinity, minHeight: Studio.touch)
                                .background {
                                    if selected { Capsule().fill(.white.opacity(0.13)).padding(4) }
                                }
                                .contentShape(Rectangle())
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(inline && selected ? "Current zoom" : "Zoom to \(label(factor))")
                                .accessibilityValue(label(value))
                                .accessibilityHint("Swipe up or down for precision zoom.")
                                .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
                                .accessibilityAction {
                                    if inline && selected { open() }
                                    else { model.zoom(to: factor, ramp: true) }
                                }
                                .accessibilityAction(named: "Open zoom dial") { open() }
                                .accessibilityAdjustableAction(adjust)
                        }
                    }
                    .background { if floating { Capsule().fill(Studio.overPhoto).padding(.vertical, 2) } }
                    .overlay(alignment: atTop ? .bottom : .top) {
                        if between && !inline {
                            Text(label(value)).font(Studio.value).foregroundStyle(Color.signal)
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(Studio.overPhoto, in: Capsule())
                                .offset(y: atTop ? 26 : -26)
                        }
                    }
                }
            }
            .frame(width: expanded ? diameter : width, height: expanded ? height : Studio.touch)
            // One stable hit surface survives resizing and the first recognizer's entire touch.
            .overlay {
                ZoomGestures(dial: dial, value: value, tap: { fraction in
                    guard !expanded else { close(); return }
                    guard let choice = ZoomDial.stop(at: fraction, among: stops) else { return }
                    if inline && choice == value { open() }
                    else { model.zoom(to: choice, ramp: true) }
                }, began: {
                    dragging = true
                    open()
                }, scrub: { factor, crossed in
                    guard expanded else { return }
                    model.zoom(to: factor, ramp: false)
                    if crossed { crossing += 1 }
                }, ended: {
                    dragging = false
                    interaction += 1
                }).accessibilityHidden(true)
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { bounds = $0 }
            .position(x: expanded ? proxy.size.width / 2 : midpoint,
                      y: expanded ? (atTop ? height / 2 : Studio.touch - height / 2) : Studio.touch / 2)
        }
        .frame(height: Studio.touch)
        .sensoryFeedback(.selection, trigger: crossing) { _, _ in model.preferences.haptics }
        .task(id: interaction) {
            guard expanded, !dragging, !voiceOver, interaction > 0 else { return }
            do { try await Task.sleep(for: .milliseconds(1350)) } catch { return }
            close()
        }
        .onAppear { if StudioFixture.showDial { expanded = true } }
        .onDisappear { expanded = false }
    }

    private func adjust(_ direction: AccessibilityAdjustmentDirection) {
        model.zoom(to: dial.step(from: value, increasing: direction == .increment), ramp: false)
    }

    private func open() {
        interaction += 1
        withAnimation(Studio.motion(reduced)) { expanded = true }
    }

    private func close() {
        withAnimation(Studio.motion(reduced)) { expanded = false }
    }

    private func label(_ hardware: Double) -> String {
        scale.displayed(hardware).formatted(.number.precision(.fractionLength(0...2))) + "×"
    }
}

private struct GraduatedRuler: View {
    let scale: ZoomScale
    let value: Double
    let compact: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let dial = ZoomDial(scale: scale)
        let current = scale.displayed(value)
        ZStack(alignment: .top) {
            Canvas { context, size in
                let center = size.width / 2
                let radius = size.width * (compact ? 1.95 : 1.45)
                let top: CGFloat = compact ? 23 : 34
                func point(_ offset: Double, _ inset: Double) -> CGPoint {
                    let angle = offset / radius
                    return CGPoint(x: center + (radius - inset) * sin(angle),
                                   y: top + radius - (radius - inset) * cos(angle))
                }
                func tick(_ offset: Double, _ length: Double, _ color: Color, _ weight: CGFloat) {
                    var line = Path()
                    line.move(to: point(offset, 0))
                    line.addLine(to: point(offset, length))
                    context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: weight, lineCap: .round))
                }

                let lower = scale.displayed(dial.factor(from: value, drag: center))
                let upper = scale.displayed(dial.factor(from: value, drag: -center))
                let stops = Set(scale.presets + scale.lensFactors + [scale.bounds.lowerBound, scale.bounds.upperBound])
                let marks = stops.map { dial.offset(of: $0, from: value) }
                var numbers = [Double]()
                // Draw only visible ticks. Change the graduation at powers of two.
                let first = Int(floor(log2(lower)))
                let last = Int(floor(log2(upper)))
                for power in first...last {
                    let base = exp2(Double(power))
                    let step = base / 20
                    for i in 0..<20 {
                        let amount = base + Double(i) * step
                        guard (lower...upper).contains(amount) else { continue }
                        let offset = dial.offset(of: scale.hardware(forDisplayed: amount), from: value)
                        guard abs(offset) < center - 10, !marks.contains(where: { abs($0 - offset) < 3 }) else { continue }
                        let major = i.isMultiple(of: 5)
                        if major && amount >= 1 { numbers.append(scale.hardware(forDisplayed: amount)) }
                        tick(offset, major ? (compact ? 8 : 12) : (compact ? 4 : 6), .white.opacity(major || contrast == .increased ? 0.92 : 0.58), major ? 1.6 : 1)
                    }
                }
                var labels = [Double]()
                let ordered = stops.sorted {
                    let a = scale.lensFactors.contains($0), b = scale.lensFactors.contains($1)
                    return a == b ? $0 < $1 : a
                }
                for factor in ordered + numbers {
                    let offset = dial.offset(of: factor, from: value)
                    guard abs(offset) < center - 9 else { continue }
                    let lens = scale.lensFactors.contains(factor)
                    if stops.contains(factor) { tick(offset, compact ? 9 : 14, .white, lens ? 2.4 : 1.6) }
                    if lens {
                        let mark = point(offset, 0)
                        context.fill(Path(ellipseIn: CGRect(x: mark.x - 2.6, y: mark.y - 2.6, width: 5.2, height: 5.2)),
                                     with: .color(abs(offset) < 2 ? .signal : .white))
                    }
                    guard abs(offset) < center - 28, labels.allSatisfy({ abs($0 - offset) > 45 }) else { continue }
                    labels.append(offset)
                    let text = scale.displayed(factor).formatted(.number.precision(.fractionLength(0...2)))
                    let label = Text(text).font(.system(size: compact ? 11 : 12, weight: lens ? .bold : .medium).monospacedDigit())
                        .foregroundColor(stops.contains(factor) ? .white : .quiet)
                    let position = point(offset, compact ? 18 : 26)
                    if position.y <= size.height - 9 { context.draw(label, at: position) }
                }
                tick(0, compact ? 10 : 17, .signal, 3)
            }
            Text(current.formatted(.number.precision(.fractionLength(1...2))) + "×")
                .font(compact ? Studio.value : Studio.dialValue).foregroundStyle(Color.signal)
                .lineLimit(1).minimumScaleFactor(0.65)
                .frame(height: compact ? 19 : 26).padding(.top, 2)
        }
        .background(Studio.overPhoto, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.white.opacity(0.13)) }
        .clipped()
    }
}

// Measure movement in the window. The selector grows around the finger, so
// local coordinates would introduce a jump when the dial first appears.
private struct ZoomGestures: UIViewRepresentable {
    let dial: ZoomDial
    let value: Double
    let tap: (Double) -> Void
    let began: () -> Void
    let scrub: (Double, Bool) -> Void
    let ended: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        let target = context.coordinator
        let pan = UIPanGestureRecognizer(target: target, action: #selector(Coordinator.pan))
        pan.maximumNumberOfTouches = 1
        pan.delegate = target
        let hold = UILongPressGestureRecognizer(target: target, action: #selector(Coordinator.hold))
        hold.minimumPressDuration = 0.26
        let tap = UITapGestureRecognizer(target: target, action: #selector(Coordinator.tap))
        tap.require(toFail: hold)
        tap.require(toFail: pan)
        [pan, hold, tap].forEach(view.addGestureRecognizer)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { context.coordinator.parent = self }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: ZoomGestures
        var scrub: ZoomDial.Scrub?
        var origin: CGFloat = 0

        init(_ parent: ZoomGestures) { self.parent = parent }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
            let movement = pan.translation(in: nil)
            return abs(movement.x) > abs(movement.y)
        }

        @objc func tap(_ sender: UITapGestureRecognizer) {
            guard let view = sender.view else { return }
            parent.tap(sender.location(in: view).x / max(1, view.bounds.width))
        }

        @objc func pan(_ sender: UIPanGestureRecognizer) { handle(sender, distance: sender.translation(in: nil).x) }

        @objc func hold(_ sender: UILongPressGestureRecognizer) {
            let x = sender.location(in: nil).x
            if sender.state == .began { origin = x }
            handle(sender, distance: x - origin)
        }

        private func handle(_ sender: UIGestureRecognizer, distance: CGFloat) {
            switch sender.state {
            case .began:
                scrub = ZoomDial.Scrub(start: parent.value)
                parent.began()
            case .changed, .ended:
                // A stationary hold only opens the wheel, even during a preset ramp.
                if let last = scrub?.translation, last != distance,
                   let crossed = scrub?.move(to: distance, dial: parent.dial), let factor = scrub?.value {
                    parent.scrub(factor, crossed)
                }
            default: break
            }
            if sender.state == .ended || sender.state == .cancelled || sender.state == .failed {
                scrub = nil
                parent.ended()
            }
        }
    }
}
