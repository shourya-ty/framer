import SwiftUI

struct GuideDisplay {
    let session: GuideSession
    let ready: Bool
    let still: Bool
    var cue: GuideCue { session.alignment.cue }

    @MainActor init(_ model: CameraViewModel) {
        #if DEBUG && targetEnvironment(simulator)
        if model.testing && StudioFixture.camera {
            // Simulate inputs on a copy. Never publish static readiness to
            // the camera, haptics or shutter.
            var sample = model.guide
            switch StudioFixture.name {
            case "search": sample = GuideSession()
            case "align": sample.observe(GuideMatch(region: CGRect(x: 0.31, y: 0.19, width: 0.63, height: 0.63), cue: .right))
            case "ready":
                for _ in 0..<2 { sample.observe(GuideMatch(region: .frame, cue: .aligned)) }
            default: break
            }
            session = sample
            ready = sample.phase == .ready
            still = false
            return
        }
        #endif
        session = model.guide
        ready = model.ready
        still = model.testing
    }
}

struct GuidePanel: View {
    let model: CameraViewModel
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let display = GuideDisplay(model)
        Group {
            if let target = display.session.target {
                HStack(spacing: 12) {
                    Button { expanded = true } label: {
                        Image(decorative: target.item.preview, scale: 1)
                            .resizable().scaledToFit().frame(width: 58, height: 60)
                            .overlay(alignment: .bottomTrailing) {
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                                    .font(.system(size: 10, weight: .bold)).padding(4)
                                    .background(Studio.overPhoto, in: Circle())
                            }
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Enlarge suggested photo")
                    .accessibilityHint(target.item.intent)
                    VStack(alignment: .leading, spacing: 2) {
                        if display.session.phase == .found || display.still {
                            Text(target.item.intent).font(Studio.caption).foregroundStyle(Color.quiet)
                        }
                        direction(display).font(Studio.cue)
                    }
                    .lineLimit(1).minimumScaleFactor(0.72)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .contain)
                    Button(action: model.endGuide) {
                        Label("Skip", systemImage: "forward.end").font(.footnote.weight(.medium))
                            .frame(minWidth: 48, minHeight: Studio.touch)
                    }
                    .accessibilityLabel("Skip and look for another shot")
                }
                .buttonStyle(.plain)
                .onAppear {
                    #if DEBUG && targetEnvironment(simulator)
                    if StudioFixture.name == "target" { expanded = true }
                    #endif
                }
                .sheet(isPresented: $expanded) {
                    NavigationStack {
                        VStack(spacing: 16) {
                            Image(decorative: target.item.preview, scale: 1)
                                .resizable().scaledToFit().accessibilityLabel("Suggested framing")
                            Text(target.item.intent).font(.headline)
                            if !target.item.reason.isEmpty {
                                Text(target.item.reason).font(.subheadline)
                                    .foregroundStyle(Color.quiet).multilineTextAlignment(.center)
                            }
                        }
                        .padding().frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.black)
                        .navigationTitle("Suggested photo").navigationBarTitleDisplayMode(.inline)
                        .toolbar { Button("Done") { expanded = false } }
                    }.presentationDetents([.large])
                }
            } else {
                let scan = display.session.inviteScan && !display.still
                Label(scan ? "Scan slowly for another angle" :
                        display.still && model.discovery != nil ? "No clear shot here" : "Looking for a shot…",
                      systemImage: scan ? "arrow.left.and.right" : "viewfinder")
                    .font(.subheadline.weight(.medium)).foregroundStyle(Color.quiet)
            }
        }
        .animation(Studio.motion(reduced), value: display.session.phase)
        .onChange(of: expanded) { model.explaining = expanded }
        .onDisappear { model.explaining = false }
    }

    @ViewBuilder private func direction(_ display: GuideDisplay) -> some View {
        if display.ready {
            Text("Ready to capture").foregroundStyle(Color.signal)
        } else if display.still {
            Text("Suggested view")
        } else if model.zooming {
            Text("Checking framing…")
        } else if let factor = model.suggestedZoom {
            let zoom = model.controls.scale.displayed(factor)
            Button { model.zoom(to: factor, ramp: true) } label: {
                Label("Use \(zoom.formatted(.number.precision(.fractionLength(0...2))))× zoom",
                      systemImage: factor < model.controls.zoom ? "minus.magnifyingglass" : "plus.magnifyingglass")
                    .foregroundStyle(Color.signal)
                    .frame(minHeight: Studio.touch).contentShape(Rectangle())
            }
        } else if display.cue == .tighter || display.cue == .wider {
            Text("Zoom unavailable")
        } else if display.session.phase == .ready {
            Text("Checking camera…")
        } else if display.session.phase == .found {
            Text("Frame this view")
        } else {
            Text(display.cue.rawValue)
        }
    }
}

struct GuideOverlay: View {
    let model: CameraViewModel
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let display = GuideDisplay(model)
        GeometryReader { proxy in
            let bounds = CGRect(origin: .zero, size: proxy.size)
            if let region = display.session.alignment.region {
                let box = display.ready ? bounds : region.pixels(in: proxy.size).intersection(bounds)
                if !box.isNull && min(box.width, box.height) > 16 {
                    if !display.ready && region.area < 0.90 {
                        Path { path in
                            path.addRect(bounds)
                            path.addRect(box)
                        }.fill(.black.opacity(0.22), style: FillStyle(eoFill: true))
                    }
                    FrameMarks(color: display.ready ? .signal : .white, length: display.ready ? 22 : 16,
                               weight: display.ready ? 2.6 : 1.8)
                        .frame(width: box.width - 12, height: box.height - 12)
                        .position(x: box.midX, y: box.midY)
                        .animation(Studio.motion(reduced), value: box)
                        .animation(Studio.motion(reduced), value: display.ready)
                    if [.left, .right, .up, .down].contains(display.cue) {
                        Image(systemName: display.cue.symbol)
                            .font(.title2.weight(.semibold)).foregroundStyle(.white)
                            .frame(width: 42, height: 42).background(Studio.overPhoto, in: Circle())
                            .position(x: bounds.midX, y: bounds.midY)
                    }
                }
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}
