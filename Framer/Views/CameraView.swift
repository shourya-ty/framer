import SwiftUI
import UniformTypeIdentifiers

struct CameraView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var model = CameraViewModel()
    @State private var focusPoint: CGPoint?
    @State private var importing = false
    #if DEBUG
    @State private var comparing = false
    #endif
    @State private var exposureOpen = false
    @State private var showRecent = false
    @State private var focusID = 0

    var body: some View {
        ZStack {
            Color(white: 0.045).ignoresSafeArea()
            if let photo = model.photo {
                PhotoReviewView(photo: photo, busy: model.busy, retake: model.retake, save: model.save)
            } else {
                VStack(spacing: 0) {
                    toolbar
                    GeometryReader { proxy in
                        Group {
                            #if DEBUG
                            if let test = model.testImage {
                                Image(decorative: test.image, scale: 1)
                                    .resizable().scaledToFit()
                                    .overlay { overlays }
                                    .accessibilityLabel("Static test image")
                            } else { viewfinder }
                            #else
                            viewfinder
                            #endif
                        }
                        .frame(width: proxy.size.width, height: proxy.size.height)
                    }
                    guidance
                    controls
                    modes
                }
            }
        }
        .task { await model.observe() }
        .task { await model.observeAnalysis() }
        .task { await model.observeLenses() }
        .onChange(of: model.status) { _, state in
            if state != .running { focusPoint = nil; exposureOpen = false }
        }
        .onChange(of: model.zooming) { _, zooming in if zooming { focusPoint = nil } }
        .sheet(isPresented: $showRecent) {
            NavigationStack {
                if let recent = model.recent {
                    Image(decorative: recent, scale: 1).resizable().scaledToFit()
                        .navigationTitle("Last saved photo")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { Button("Done") { showRecent = false } }
                }
            }
            .preferredColorScheme(.dark)
        }
        #if DEBUG
        .sheet(isPresented: $comparing) {
            if let sample = model.testImage, let result = model.discovery {
                StillComparisonView(image: sample.image, result: result, shot: model.target?.item, angle: model.level)
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image]) { result in
            do { model.loadImage(try result.get()) }
            catch { model.message = error.localizedDescription }
        }
        #if targetEnvironment(simulator)
        .task {
            guard !model.testing else { return }
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-FramerGuide") { model.mode = .guide }
            if args.contains("-FramerDiagnostics") { model.diagnostics = true }
            let fixture = URL.documentsDirectory.appendingPathComponent("FramerTest.jpg")
            model.loadImage(args.contains("-FramerFixture") ? fixture : nil)
        }
        #endif
        #endif
        .onChange(of: scenePhase, initial: true) { _, phase in
            model.update(active: phase == .active)
        }
        .onDisappear { model.update(active: false) }
        .alert("Framer", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK") { model.message = nil }
        } message: { Text(model.message ?? "") }
    }

    private var toolbar: some View {
        HStack(spacing: 2) {
            if model.testing {
                Text("TEST IMAGE").font(.caption.bold()).tracking(1.5).padding(.leading, 8)
            } else {
                flashMenu
                timerMenu
            }
            Spacer()
            Button { model.grid.toggle() } label: {
                Image(systemName: "grid").frame(width: 44, height: 44)
                    .foregroundStyle(model.grid ? Color.signal : .white)
            }
            .accessibilityLabel("Thirds grid")
            .accessibilityValue(model.grid ? "On" : "Off")
            Menu {
                Toggle("Diagnostics", isOn: $model.diagnostics)
                if model.diagnostics {
                    Toggle("Compare raw boxes", isOn: $model.compareBoxes)
                }
                #if DEBUG
                Button("Open test image…", systemImage: "photo") { importing = true }
                Button("Sample scene", systemImage: "sailboat") { model.loadImage(nil) }
                if model.testing {
                    if model.mode == .guide && model.discovery != nil {
                        Button("Compare frames…", systemImage: "rectangle.split.2x1") { comparing = true }
                    }
                    Button("Return to camera", systemImage: "camera", action: model.returnToCamera)
                }
                #endif
            } label: { Image(systemName: "ellipsis.circle").frame(width: 44, height: 44) }
            .accessibilityLabel("Viewfinder options")
            .disabled(model.busy || model.countdown != nil)
        }
        .tint(.white)
        .padding(.horizontal, 12)
        .overlay {
            if model.diagnostics, let level = model.level {
                Label(String(format: "%.1f°", abs(level)), systemImage: abs(level) <= 1
                      ? "equal" : level > 0 ? "arrow.clockwise" : "arrow.counterclockwise")
                    .font(.caption.monospacedDigit().bold())
                    .foregroundStyle(abs(level) <= 1 ? Color.signal : .white)
            } else if !model.testing {
                Text("FRAMER").font(.caption2.bold()).tracking(2.5).foregroundStyle(.secondary)
            }
        }
        .frame(height: 46)
    }

    private var flashMenu: some View {
        Menu {
            Picker("Flash", selection: $model.flash) {
                ForEach(model.controls.flashModes, id: \.rawValue) { mode in
                    Text(mode == .auto ? "Auto" : mode == .on ? "On" : "Off").tag(mode)
                }
            }
        } label: {
            Image(systemName: model.flash == .auto ? "bolt.badge.a" : model.flash == .on ? "bolt.fill" : "bolt.slash")
                .foregroundStyle(model.flash == .off ? .white : Color.signal)
                .frame(width: 44, height: 44)
        }
        .disabled(model.controls.flashModes.count < 2 || model.busy || model.countdown != nil)
        .accessibilityLabel("Flash")
        .accessibilityValue(model.flash == .auto ? "Auto" : model.flash == .on ? "On" : "Off")
    }

    private var timerMenu: some View {
        Menu {
            Picker("Self-timer", selection: $model.timerSeconds) {
                Text("Off").tag(0)
                Text("3 seconds").tag(3)
                Text("10 seconds").tag(10)
            }
        } label: {
            HStack(spacing: 2) {
                Image(systemName: "timer")
                if model.timerSeconds > 0 { Text("\(model.timerSeconds)").font(.caption.bold()) }
            }
            .foregroundStyle(model.timerSeconds == 0 ? .white : Color.signal)
            .frame(width: 44, height: 44)
        }
        .accessibilityLabel("Self-timer")
        .accessibilityValue(model.timerSeconds == 0 ? "Off" : "\(model.timerSeconds) seconds")
        .disabled(model.countdown != nil || model.busy)
    }

    private var viewfinder: some View {
        ZStack {
            Color.black
            CameraPreviewView(preview: model.preview).opacity(model.status == .running ? 1 : 0)
            switch model.status {
            case .stopped: ProgressView()
            case .interrupted: Text("Camera interrupted · Waiting to resume")
            case .denied:
                ContentUnavailableView {
                    Label("Camera access needed", systemImage: "camera")
                } description: { Text("Allow camera access in Settings to use the viewfinder.") }
                actions: { Button("Open Settings") { openURL(URL(string: UIApplication.openSettingsURLString)!) } }
            case .failed(let text):
                ContentUnavailableView {
                    Label("Camera unavailable", systemImage: "camera")
                } description: { Text(text) }
                actions: { Button("Try again") { model.update(active: true) } }
            case .running:
                overlays
                if let focusPoint {
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(.yellow, lineWidth: 1.5)
                        .frame(width: 60, height: 60)
                        .shadow(radius: 1)
                        .position(focusPoint)
                        .allowsHitTesting(false)
                }
                if let seconds = model.countdown {
                    Text("\(seconds)").font(.system(size: 80, weight: .light, design: .rounded))
                        .contentTransition(.numericText(countsDown: true))
                        .shadow(radius: 6).allowsHitTesting(false)
                } else {
                    VStack {
                        Spacer()
                        if exposureOpen { exposureStrip }
                        else if model.controls.scale.bounds.upperBound > model.controls.scale.bounds.lowerBound {
                            ZoomStrip(model: model)
                        }
                    }
                    .padding(.bottom, 10)
                }
            }
        }
        .clipped()
        .aspectRatio(3.0 / 4.0, contentMode: .fit)
        .background {
            GeometryReader { proxy in
                Color.clear.onChange(of: proxy.size, initial: true) { _, size in model.viewport = size }
            }
        }
        .task(id: focusID) {
            guard focusPoint != nil else { return }
            do { try await Task.sleep(for: .milliseconds(900)) } catch { return }
            withAnimation(.easeOut(duration: 0.15)) { focusPoint = nil }
        }
    }

    private var overlays: some View {
        ZStack(alignment: .topTrailing) {
            Color.clear
            if model.grid && model.target == nil { ThirdsGrid().allowsHitTesting(false) }
            if model.mode == .guide { GuideOverlay(model: model) }
            if model.coaching || model.diagnostics { CompositionOverlay(model: model) }
            ViewfinderGestures(model: model) { point in
                focusPoint = point
                focusID += 1
                model.focus(at: point)
            }
            if model.tracker.locked {
                Button(action: model.releaseSubject) {
                    Label("Release", systemImage: "lock.fill")
                        .font(.caption.weight(.semibold)).foregroundStyle(Color.signal)
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .background(.black.opacity(0.72), in: Capsule())
                }
                .accessibilityLabel("Release composition subject")
                .padding(10)
            }
        }
        .clipped()
    }

    private var exposureStrip: some View {
        HStack(spacing: 10) {
            Button(String(format: "%+.1f EV", model.controls.bias)) { model.expose(0) }
                .font(.caption.monospacedDigit().bold()).frame(width: 58)
                .accessibilityLabel("Reset exposure compensation")
            Slider(value: Binding(get: { model.controls.bias }, set: model.expose),
                   in: model.controls.exposure, step: 0.1)
                .accessibilityLabel("Exposure compensation")
            Button { exposureOpen = false } label: {
                Image(systemName: "checkmark").frame(width: 36, height: 44)
            }
            .accessibilityLabel("Done")
        }
        .padding(.horizontal, 14)
        .background(.black.opacity(0.72), in: Capsule())
        .padding(.horizontal, 14)
    }

    private var guidance: some View {
        Group {
            if model.selecting { Text("Lift on a subject to lock") }
            else if let hint = model.hint { Text(hint) }
            else if model.countdown != nil { Text("Tap shutter to cancel") }
            else if model.analysisFailed { Text("Analysis unavailable") }
            else if model.mode == .guide { GuidePanel(model: model) }
            else if model.coaching { CoachVerdict(model: model) }
            else { Color.clear.frame(height: 1) }
        }
        .foregroundStyle(.secondary)
        .font(.subheadline.weight(.medium))
        .multilineTextAlignment(.center)
        .padding(.horizontal, 12)
        .frame(height: model.mode == .guide ? 68 : 52)
    }

    private var controls: some View {
        HStack {
            Button { showRecent = true } label: {
                if let recent = model.recent {
                    Image(decorative: recent, scale: 1).resizable().scaledToFill()
                        .frame(width: 46, height: 46).clipShape(RoundedRectangle(cornerRadius: 10))
                } else {
                    Image(systemName: "photo").frame(width: 46, height: 46)
                        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                }
            }
            .tint(.white)
            .accessibilityLabel("Last saved photo")
            .disabled(model.recent == nil || model.busy || model.countdown != nil)
            Spacer()
            #if DEBUG
            if model.testing {
                Button("Open image", systemImage: "photo", action: { importing = true })
                    .font(.subheadline.bold()).buttonStyle(.bordered).buttonBorderShape(.capsule)
                    .disabled(model.busy).frame(height: 76)
            } else { shutter }
            #else
            shutter
            #endif
            Spacer()
            Button { exposureOpen.toggle() } label: {
                VStack(spacing: 2) {
                    Image(systemName: "plusminus.circle").font(.title2)
                    if model.controls.bias != 0 {
                        Text(String(format: "%+.1f", model.controls.bias)).font(.caption2.monospacedDigit())
                    }
                }.frame(width: 46, height: 46)
            }
            .tint(exposureOpen || model.controls.bias != 0 ? Color.signal : .white)
            .accessibilityLabel("Exposure compensation")
            .disabled(model.status != .running || model.controls.exposure == 0...0 || model.busy || model.countdown != nil)
        }
        .padding(.horizontal, 32)
        .frame(height: 82)
    }

    private var shutter: some View {
        Button {
            exposureOpen = false
            model.shutter()
        } label: {
            ZStack {
                Circle().stroke(model.ready ? Color.signal : .white, lineWidth: 3)
                if model.busy { ProgressView() }
                else if model.countdown != nil {
                    RoundedRectangle(cornerRadius: 6).fill(Color.signal).frame(width: 26, height: 26)
                } else { Circle().fill(.white).padding(6) }
            }.frame(width: 74, height: 74)
        }
        .tint(.white)
        .disabled(model.busy || model.status != .running || model.zooming)
        .accessibilityLabel(model.countdown == nil ? "Take photo" : "Cancel timer")
    }

    private var modes: some View {
        HStack(spacing: 0) {
            ForEach(CameraMode.allCases, id: \.self) { mode($0) }
        }
        .padding(.vertical, 4)
        .disabled(model.busy || model.countdown != nil)
    }

    private func mode(_ value: CameraMode) -> some View {
        Button {
            model.mode = value
        } label: {
            Text(value.rawValue.uppercased()).font(.caption.weight(.semibold)).tracking(1.8)
                .foregroundStyle(model.mode == value ? Color.signal : .white.opacity(0.65))
                .frame(width: 100, height: 44)
                .background {
                    if model.mode == value { Capsule().fill(.white.opacity(0.08)).padding(.vertical, 5) }
                }
        }
        .accessibilityAddTraits(model.mode == value ? .isSelected : [])
    }
}

private struct ZoomStrip: View {
    let model: CameraViewModel

    var body: some View {
        let scale = model.controls.scale
        let value = model.controls.zoom
        let between = !scale.presets.contains { abs($0 - value) < 0.01 }
        HStack(spacing: 0) {
            if between {
                Text(label(scale.displayed(value)))
                    .font(.caption.monospacedDigit().bold()).foregroundStyle(Color.signal)
                    .padding(.horizontal, 8)
                Divider().frame(height: 15)
            }
            ForEach(scale.presets, id: \.self) { factor in
                let active = abs(factor - value) < 0.01
                Button { model.zoom(to: factor, ramp: true) } label: {
                    Text(label(scale.displayed(factor)))
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(active ? Color.signal : .white)
                        .frame(minWidth: 46, minHeight: 42)
                        .background { if active { Capsule().fill(.white.opacity(0.16)).padding(4) } }
                }
                .accessibilityLabel("Zoom to " + label(scale.displayed(factor)))
            }
        }
        .padding(.horizontal, 2)
        .background(.black.opacity(0.58), in: Capsule())
    }

    private func label(_ zoom: Double) -> String {
        abs(zoom.rounded() - zoom) < 0.01 ? String(format: "%.0f×", zoom) : String(format: "%.1f×", zoom)
    }
}
