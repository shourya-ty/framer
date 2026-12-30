import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct CameraView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @StateObject private var model = CameraViewModel()
    @State private var lastFlash = 0
    @State private var appeared = false
    @State private var focusPoint: CGPoint?
    @State private var importing = false
    #if DEBUG
    @State private var comparing = false
    @State private var reviewingFile = false
    #endif
    @State private var exposureOpen = false
    #if DEBUG && targetEnvironment(simulator)
    @State private var settings = ProcessInfo.processInfo.arguments.contains("-FramerPerformance")
    #else
    @State private var settings = false
    #endif
    @State private var picking = false
    @State private var selection: PhotosPickerItem?
    @State private var focusID = 0

    var body: some View {
        ZStack {
            Color(white: 0.045).ignoresSafeArea()
            if let editor = model.editor {
                PhotoReviewView(editor: editor, busy: model.busy, state: model.originalState,
                                retake: model.retake, save: model.save)
                    .id(editor.photo.id)
                    .onAppear {
                        let id = editor.photo.id
                        DisplayCheckpoint.next { model.reviewDisplayed(id: id) }
                    }
            } else if model.file != nil && !model.busy {
                VStack(spacing: 20) {
                    Text("Preview unavailable")
                    if model.originalState.canSave {
                        Button("Save Original") { model.save(.original) }
                    }
                    Button(model.originalState.protected || model.originalState == .saving ? "Close" : "Discard and retake", action: model.retake)
                }
            } else {
                cameraBody.disabled(model.importing)
                if model.importing {
                    VStack(spacing: 16) {
                        ProgressView("Loading photo…")
                        Button("Cancel", action: model.cancelImport)
                    }.padding(28).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
                }
            }
        }
        .background { OrientationReader(changed: model.rotate) }
        .background {
            HardwareShutter(enabled: model.canShoot && !settings && !picking && !importing) {
                exposureOpen = false
                model.shutter()
            }
        }
        .onAppear {
            if !appeared, let launch = CameraPerformance.launch {
                appeared = true
                DisplayCheckpoint.next { CameraPerformance.record(.interface, since: launch) }
            }
        }
        .onChange(of: model.viewfinderVisible, initial: true) { _, visible in model.visibilityChanged(visible) }
        .onChange(of: model.canShoot, initial: true) { _, ready in if ready { model.shutterAvailable() } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            model.memoryWarning()
        }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
            model.thermalChanged()
        }
        .task(id: model.shutterCount) {
            guard model.shutterCount > 0 else { return }
            DisplayCheckpoint.next { model.feedbackDisplayed() }
            do { try await Task.sleep(for: .milliseconds(85)) } catch { return }
            lastFlash = model.shutterCount
        }
        .sensoryFeedback(.impact(weight: .light), trigger: model.shutterCount) { _, _ in model.preferences.haptics }
        .task { await model.observeHardware() }
        .task { await model.observeReadiness() }
        .task { await model.observe() }
        .task { await model.observeAnalysis() }
        .task { await model.observeLenses() }
        .onChange(of: model.status) { _, state in
            if state != .running { focusPoint = nil; exposureOpen = false }
        }
        .onChange(of: model.zooming) { _, zooming in if zooming { focusPoint = nil } }
        .onChange(of: model.geometry) { focusPoint = nil }
        .sheet(isPresented: $settings) { CameraSettings(model: model) }
        .photosPicker(isPresented: $picking, selection: $selection, matching: .images, preferredItemEncoding: .current)
        .onChange(of: selection) { _, item in
            if let item { model.pick(item); selection = nil }
        }
        #if DEBUG
        .sheet(isPresented: $comparing) {
            if let sample = model.testImage, let result = model.discovery {
                StillComparisonView(image: sample.image, result: result, shot: model.target?.item, angle: model.level)
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image]) { result in
            do {
                let url = try result.get()
                if reviewingFile { model.loadReview(url) } else { model.loadImage(url) }
            }
            catch { model.message = error.localizedDescription }
        }
        #if targetEnvironment(simulator)
        .task {
            // Hosted unit tests provide their own inputs. Avoid running the
            // simulator demo's separate Vision pass alongside the measurements.
            guard !model.testing, ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-FramerGuide") { model.mode = .guide }
            if args.contains("-FramerDiagnostics") { model.diagnostics = true }
            let fixture = URL.documentsDirectory.appendingPathComponent(
                args.contains("-FramerReview") ? "FramerReview.jpg" : "FramerTest.jpg")
            let url = args.contains("-FramerFixture") ? fixture : nil
            if args.contains("-FramerReview") { model.loadReview(url) } else { model.loadImage(url) }
        }
        #endif
        #endif
        .onChange(of: scenePhase, initial: true) { _, phase in
            model.update(active: phase == .active)
            if phase == .background { model.background() }
        }
        .onDisappear { model.update(active: false) }
        .alert("Framer", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            if model.needsLibrarySettings {
                Button("Open Settings") { openURL(URL(string: UIApplication.openSettingsURLString)!) }
            }
            Button("OK") { model.message = nil }
        } message: { Text(model.message ?? "") }
    }

    @Environment(\.verticalSizeClass) private var verticalSize
    private var landscape: Bool { verticalSize == .compact }
    private var rail: AnyLayout {
        landscape ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
    }

    private var cameraBody: some View {
        let layout = landscape ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        return layout {
            toolbar.opacity(model.controlsFullscreen ? 0 : 1)
            VStack(spacing: 0) {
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
                guidance.opacity(model.controlsFullscreen ? 0 : 1)
                if !model.testing && model.preferences.behavior.automatic {
                    Text(model.pendingCount > 0 ? "Saving \(model.pendingCount) · Full original only" :
                         model.preferences.behavior == .quick ? "Quick · Full original only" : "Auto-save original + review")
                        .font(.caption2.weight(.medium)).foregroundStyle(Color.signal)
                        .padding(.bottom, 4)
                }
            }
            controls
            modes.opacity(model.controlsFullscreen ? 0 : 1)
        }
    }

    private var toolbar: some View {
        rail {
            if model.testing {
                Text("TEST").font(.caption.bold()).tracking(1).frame(width: 44, height: 44)
            } else {
                if model.controls.flashModes.count > 1 { flashMenu }
                timerMenu
                Menu {
                    Picker("Frame", selection: $model.preferences.aspect) {
                        ForEach(PhotoAspect.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                } label: {
                    Text(model.preferences.aspect.rawValue).font(.subheadline.bold()).frame(width: 46, height: 44)
                }
                .accessibilityLabel("Photo aspect ratio")
                .accessibilityValue(model.preferences.aspect.rawValue)
                .disabled(model.busy || model.countdown != nil)
            }
            Spacer(minLength: 0)
            if model.undoChange != nil && !model.testing && model.status == .running {
                Button("Undo", systemImage: "arrow.uturn.backward", action: model.undoAdjustment)
                    .labelStyle(.iconOnly).foregroundStyle(Color.signal).frame(width: 44, height: 44)
                    .disabled(model.settingPending || model.busy || model.zooming || model.countdown != nil)
            }
            Spacer(minLength: 0)
            if model.controls.canSwitch && !model.testing {
                Button("Switch camera", systemImage: "arrow.triangle.2.circlepath.camera", action: model.switchCamera)
                    .font(.title3).labelStyle(.iconOnly).frame(width: 44, height: 44)
                    .disabled(model.status != .running || model.busy || model.hasPending || model.zooming || model.countdown != nil || model.settingPending)
            }
            Button { model.preferences.grid.toggle() } label: {
                Image(systemName: "grid").frame(width: 44, height: 44)
                    .foregroundStyle(model.grid ? Color.signal : .white)
            }
            .accessibilityLabel("Thirds grid")
            .accessibilityValue(model.grid ? "On" : "Off")
            Menu {
                Button("Camera settings", systemImage: "gearshape") { settings = true }
                Button("Choose photo…", systemImage: "photo.on.rectangle") { picking = true }
                Toggle("Diagnostics", isOn: $model.diagnostics)
                if model.diagnostics {
                    Toggle("Compare raw boxes", isOn: $model.compareBoxes)
                }
                #if DEBUG
                Button("Open test image…", systemImage: "photo") { reviewingFile = false; importing = true }
                Button("Review test photo…", systemImage: "slider.horizontal.3") { reviewingFile = true; importing = true }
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
            .disabled(model.busy || model.hasPending || model.countdown != nil)
        }
        .tint(.white)
        .padding(landscape ? .vertical : .horizontal, 6)
        .frame(width: landscape ? 52 : nil, height: landscape ? nil : 46)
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
                if lastFlash != model.shutterCount { Color.black.opacity(0.45).allowsHitTesting(false) }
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
                        if exposureOpen && model.controls.exposure.lowerBound < model.controls.exposure.upperBound { exposureStrip }
                        else if model.controls.scale.bounds.upperBound > model.controls.scale.bounds.lowerBound {
                            ZoomStrip(model: model)
                        }
                    }
                    .padding(.bottom, 10)
                }
            }
        }
        .clipped()
        .aspectRatio(model.geometry.ratio, contentMode: .fit)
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
            if model.preferences.level && !model.testing {
                CameraLevel(orientation: model.orientation)
            }
            if model.grid && model.target == nil { ThirdsGrid().allowsHitTesting(false) }
            if model.mode == .guide { GuideOverlay(model: model) }
            if model.coaching || model.diagnostics { CompositionOverlay(model: model) }
            ViewfinderGestures(model: model) { point in
                guard model.controls.canMeterOrFocus else { return }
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
            Slider(value: Binding(get: { model.pendingBias ?? model.controls.bias }, set: model.expose),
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
            else if model.settingPending { Text("Checking camera…") }
            else if let proposal = model.suggestion, !exposureOpen {
                CapturePrompt(proposal: proposal, model: model)
            }
            else if model.mode == .guide { GuidePanel(model: model) }
            else if model.coaching { CoachVerdict(model: model) }
            else { Color.clear.frame(height: 1) }
        }
        .foregroundStyle(.secondary)
        .font(.subheadline.weight(.medium))
        .multilineTextAlignment(.center)
        .padding(.horizontal, 12)
        .frame(height: model.mode == .guide ? 68 : 52)
        .sensoryFeedback(.impact(weight: .light), trigger: model.ready) { _, ready in ready && model.preferences.haptics }
    }

    private var controls: some View {
        rail {
            Button {
                if model.recent == nil { picking = true } else { model.openRecent() }
            } label: {
                if let recent = model.recent?.thumbnail {
                    Image(decorative: recent, scale: 1).resizable().scaledToFill()
                        .frame(width: 46, height: 46).clipShape(RoundedRectangle(cornerRadius: 10))
                } else {
                    Image(systemName: "photo").frame(width: 46, height: 46)
                        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                }
            }
            .tint(.white)
            .accessibilityLabel(model.recent == nil ? "Choose photo" : "Edit last saved photo")
            .disabled(model.busy || model.hasPending || model.countdown != nil)
            Spacer()
            #if DEBUG
            if model.testing {
                Button("Open image", systemImage: "photo", action: { reviewingFile = false; importing = true })
                    .labelStyle(.iconOnly)
                    .font(.subheadline.bold()).buttonStyle(.bordered).buttonBorderShape(.capsule)
                    .disabled(model.busy).frame(height: 76)
            } else { shutter }
            #else
            shutter
            #endif
            Spacer()
            if model.controls.exposure.lowerBound < model.controls.exposure.upperBound {
                exposureButton
            } else { Color.clear.frame(width: 46, height: 46) }
        }
        .padding(landscape ? .vertical : .horizontal, landscape ? 16 : 32)
        .frame(width: landscape ? 90 : nil, height: landscape ? nil : 82)
    }

    private var exposureButton: some View {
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
        .disabled(model.status != .running || model.busy || model.countdown != nil)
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
        .disabled(!model.canShoot)
        .opacity(model.canShoot || model.busy ? 1 : 0.55)
        .accessibilityLabel(model.countdown == nil ? "Take photo" : "Cancel timer")
    }

    private var modes: some View {
        rail {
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
                .frame(width: landscape ? 76 : 96, height: landscape ? 62 : 44)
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
