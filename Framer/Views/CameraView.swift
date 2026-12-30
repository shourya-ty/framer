import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct CameraView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @StateObject private var model = CameraViewModel()
    @State private var lastFlash = 0
    @State private var saveConfirmed = false
    @State private var confirmedAlignment = false
    @State private var appeared = false
    @State private var focusPoint: CGPoint?
    @State private var importing = false
    #if DEBUG
    @State private var comparing = false
    @State private var reviewingFile = false
    #endif
    @AppStorage("camera.introduction.v1") private var introduced = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var exposureOpen = StudioFixture.name == "exposure"
    @State private var help = false
    #if DEBUG && targetEnvironment(simulator)
    @State private var settings = ProcessInfo.processInfo.arguments.contains("-FramerPerformance") || StudioFixture.name == "settings"
    #else
    @State private var settings = false
    #endif
    @State private var picking = false
    @State private var selection: PhotosPickerItem?
    @State private var focusID = 0

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let editor = model.editor {
                PhotoReviewView(editor: editor, haptics: model.preferences.haptics, busy: model.busy, state: model.originalState,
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
        .foregroundStyle(Color.paper)
        .background { OrientationReader(changed: model.rotate) }
        .background {
            HardwareShutter(enabled: model.canShoot && !settings && !help && !picking && !importing) {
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
        .task(id: model.completedSaves) {
            guard model.completedSaves > 0 else { return }
            AccessibilityNotification.Announcement(model.saveNotice).post()
            saveConfirmed = true
            do { try await Task.sleep(for: .seconds(1.6)) } catch { return }
            saveConfirmed = false
        }
        .task(id: model.shutterCount) {
            guard model.shutterCount > 0 else { return }
            DisplayCheckpoint.next { model.feedbackDisplayed() }
            do { try await Task.sleep(for: .milliseconds(85)) } catch { return }
            lastFlash = model.shutterCount
        }
        .sensoryFeedback(Studio.feedback, trigger: model.shutterCount) { _, _ in model.preferences.haptics }
        // AE/AF can settle more than once during a single confirmed match.
        .onChange(of: model.guide.phase) { _, phase in
            if phase != .ready { confirmedAlignment = false }
        }
        .onChange(of: model.ready) { _, ready in
            if ready && !confirmedAlignment { confirmedAlignment = true }
        }
        .sensoryFeedback(Studio.feedback, trigger: confirmedAlignment) { _, ready in
            ready && model.preferences.haptics
        }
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
        .sheet(isPresented: $help) {
            NavigationStack {
                CameraHelp().toolbar { Button("Done") { help = false } }
            }
        }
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
            if args.contains("-FramerGuide") || ["guide", "align", "ready", "target", "search"].contains(StudioFixture.name) {
                model.mode = .guide
            }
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

    private var hardware: CameraControls {
        #if DEBUG && targetEnvironment(simulator)
        if model.testing && StudioFixture.camera {
            var sample = CameraControls()
            sample.scale = ZoomScale(bounds: 1...16, switchFactors: [2, 6], wideIndex: 1, nativeCrops: [4])
            sample.zoom = 2
            sample.canSwitch = true
            sample.flashModes = [.off, .auto, .on]
            sample.exposure = -2...2
            return sample
        }
        #endif
        return model.controls
    }

    private var introduction: Bool {
        !introduced && (!model.testing || StudioFixture.name == "welcome") &&
            model.target == nil && !model.tracker.locked && model.suggestion == nil && model.countdown == nil
    }

    private var cameraBody: some View {
        let layout = landscape ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        return layout {
            toolbar.opacity(model.controlsFullscreen ? 0 : 1)
            VStack(spacing: 0) {
                GeometryReader { proxy in
                    Group {
                        #if DEBUG
                        if let test = model.testImage, model.mode == .photo, let format = StudioFixture.format {
                            // Exercise aspect fill without changing saved preferences or mapping static evidence to a crop.
                            Color.black.aspectRatio(format.ratio(landscape: landscape), contentMode: .fit)
                                .overlay { Image(decorative: test.image, scale: 1).resizable().scaledToFill() }
                                .clipped()
                                .overlay { overlays }
                                .overlay(alignment: .bottom) { opticalOverlay }
                        } else if let test = model.testImage {
                            Image(decorative: test.image, scale: 1)
                                .resizable().scaledToFit()
                                .overlay { overlays }
                                .overlay(alignment: .bottom) { opticalOverlay }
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
                    Text(model.pendingCount > 0 ? "Saving \(model.pendingCount) · Full original" :
                         model.preferences.behavior == .quick ? "Quick · Full original only" : "Auto-save original + review")
                        .font(Studio.caption).foregroundStyle(Color.quiet)
                        .lineLimit(1).minimumScaleFactor(0.7).padding(.bottom, 3)
                }
            }
            controls
            modes.opacity(model.controlsFullscreen ? 0 : 1)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .onChange(of: model.mode) { exposureOpen = false }
        .onChange(of: model.shutterCount) { if !introduced { introduced = true } }
    }

    private var displayedAspect: PhotoAspect {
        if model.testing && model.mode == .photo, let format = StudioFixture.format { return format }
        return model.preferences.aspect
    }

    private var toolbar: some View {
        rail {
            if model.testing && !StudioFixture.camera {
                Text("TEST").font(Studio.caption).foregroundStyle(Color.quiet).frame(width: 44)
            } else {
                flashMenu
                Spacer(minLength: 0)
                if model.timerSeconds > 0 {
                    timerMenu
                    Spacer(minLength: 0)
                }
                Menu {
                    Picker("Frame", selection: $model.preferences.aspect) {
                        ForEach(PhotoAspect.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                } label: {
                    Text(displayedAspect.rawValue)
                        .font(Studio.value).lineLimit(1).minimumScaleFactor(0.64)
                        .foregroundStyle(displayedAspect == .standard ? Color.paper : .signal)
                        .frame(width: 54, height: 44)
                }
                .accessibilityLabel("Photo aspect ratio")
                .accessibilityValue(displayedAspect.rawValue)
                .disabled(model.busy || model.countdown != nil)
            }
            Spacer(minLength: 0)
            if model.undoChange != nil && !model.testing && model.status == .running {
                Button(action: model.undoAdjustment) { ToolIcon(name: "arrow.uturn.backward", active: true) }
                    .accessibilityLabel("Undo camera adjustment")
                    .disabled(model.settingPending || model.busy || model.zooming || model.countdown != nil)
                Spacer(minLength: 0)
            }
            Menu {
                if !model.testing || StudioFixture.camera {
                    timerPicker.pickerStyle(.menu)
                }
                Toggle("Thirds grid", systemImage: "grid", isOn: $model.preferences.grid)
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
            } label: { ToolIcon(name: "ellipsis.circle") }
            .accessibilityLabel("Viewfinder options")
            .disabled(model.busy || model.hasPending || model.countdown != nil)
        }
        .tint(.white)
        .padding(landscape ? .vertical : .horizontal, Studio.gutter)
        .frame(width: landscape ? 52 : nil, height: landscape ? nil : 50)
    }

    private var flashMenu: some View {
        Menu {
            Picker("Flash", selection: $model.flash) {
                ForEach(hardware.flashModes, id: \.rawValue) { mode in
                    Text(mode == .auto ? "Auto" : mode == .on ? "On" : "Off").tag(mode)
                }
            }
        } label: {
            Image(systemName: model.flash == .auto ? "bolt.badge.a" : model.flash == .on ? "bolt.fill" : "bolt.slash")
                .foregroundStyle(model.flash == .off ? .white : Color.signal)
                .frame(width: 44, height: 44)
        }
        .disabled(hardware.flashModes.count < 2 || model.busy || model.countdown != nil)
        .accessibilityLabel("Flash")
        .accessibilityValue(model.flash == .auto ? "Auto" : model.flash == .on ? "On" : "Off")
    }

    private var timerPicker: some View {
        Picker("Self-timer", selection: $model.timerSeconds) {
            Text("Off").tag(0)
            Text("3 seconds").tag(3)
            Text("10 seconds").tag(10)
        }
    }

    private var timerMenu: some View {
        Menu {
            timerPicker
        } label: {
            HStack(spacing: 2) {
                Image(systemName: "timer")
                Text("\(model.timerSeconds)").font(.caption.bold())
            }
            .foregroundStyle(Color.signal)
            .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel("Self-timer")
        .accessibilityValue("\(model.timerSeconds) seconds")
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
                    FrameMarks(color: .yellow, length: 14, weight: 1.8)
                        .frame(width: 58, height: 58)
                        .overlay(alignment: .trailing) {
                            Image(systemName: "sun.max.fill").font(.caption2)
                                .foregroundStyle(.yellow).offset(x: 21).shadow(radius: 1)
                        }
                        .id(focusID)
                        .transition(reduced ? .identity : .scale(scale: 1.18).combined(with: .opacity))
                        .position(focusPoint)
                        .allowsHitTesting(false)
                }
                if let seconds = model.countdown {
                    Text("\(seconds)").font(.system(size: 80, weight: .light, design: .rounded))
                        .contentTransition(.numericText(countsDown: true))
                        .shadow(radius: 6).allowsHitTesting(false)
                } else { opticalOverlay }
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
            withAnimation(Studio.motion(reduced)) { focusPoint = nil }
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
            if model.diagnostics || (model.coaching && (model.selecting || model.tracker.locked ||
                (model.suggestion == nil && focusPoint == nil && !exposureOpen))) {
                CompositionOverlay(model: model)
            }
            ViewfinderGestures(model: model, focus: acquireFocus)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Viewfinder")
                .accessibilityActions {
                    if model.status == .running && model.controls.canMeterOrFocus {
                        Button("Focus at center") {
                            acquireFocus(at: CGPoint(x: model.viewport.width / 2, y: model.viewport.height / 2))
                        }
                    }
                    if model.coaching, !model.tracker.locked, model.tracker.misses == 0, let subject = model.tracker.current {
                        Button("Lock composition subject") { model.lockSubject(at: subject.center) }
                    }
                }
            if model.tracker.locked {
                Button(action: model.releaseSubject) {
                    Label("Release", systemImage: "lock.fill")
                        .font(.caption.weight(.semibold)).foregroundStyle(Color.signal)
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .background(Studio.overPhoto, in: RoundedRectangle(cornerRadius: 9))
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Release composition subject")
                .padding(10)
            }
        }
        .clipped()
    }

    private func acquireFocus(at point: CGPoint) {
        guard model.controls.canMeterOrFocus, !model.busy else { return }
        withAnimation(Studio.motion(reduced)) { focusPoint = point; focusID += 1 }
        model.focus(at: point)
    }

    private var lensesBelow: Bool {
        (model.mode == .photo || (model.coaching && exposureOpen)) &&
            !model.selecting && !introduction && model.hint == nil && model.countdown == nil
    }

    @ViewBuilder private var opticalOverlay: some View {
        if !lensesBelow && model.countdown == nil && !model.controlsFullscreen {
            // Use the pinned reference, not each noisy registration sample.
            let rect = model.target?.item.rect
            let top = rect.map { $0.maxY > 0.83 && $0.minY > 0.17 } ?? false
            lensControls
                .padding(top ? .top : .bottom, rect == nil ? Studio.gap : 17)
                .frame(maxHeight: .infinity, alignment: top ? .top : .bottom)
        }
    }

    @ViewBuilder private var lensControls: some View {
        let supported = hardware.exposure.lowerBound < hardware.exposure.upperBound
        if exposureOpen && supported {
            HStack(spacing: 4) {
                let bias = model.pendingBias ?? model.controls.bias
                Button { model.expose(0) } label: {
                    Text(String(format: "%+.1f EV", bias))
                        .font(Studio.value).lineLimit(1).minimumScaleFactor(0.7)
                        .frame(width: 74, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Reset exposure compensation")
                .accessibilityValue(String(format: "%.1f EV", bias))
                Slider(value: Binding(get: { bias }, set: model.expose), in: hardware.exposure, step: 0.1)
                    .accessibilityLabel("Exposure compensation")
                Button { withAnimation(Studio.motion(reduced)) { exposureOpen = false } } label: {
                    ToolIcon(name: "checkmark")
                }
                    .accessibilityLabel("Done adjusting exposure")
            }
            .background(Studio.overPhoto, in: RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal, 10)
        } else {
            ZStack(alignment: .trailing) {
                if hardware.scale.bounds.lowerBound < hardware.scale.bounds.upperBound {
                    ZoomStrip(model: model, hardware: hardware, floating: !lensesBelow)
                        .padding(.horizontal, supported ? 50 : 4)
                        .frame(maxWidth: .infinity)
                }
                if supported {
                    Button { withAnimation(Studio.motion(reduced)) { exposureOpen = true } } label: {
                        if model.controls.bias == 0 {
                            ToolIcon(name: "plusminus", floating: !lensesBelow)
                        } else {
                            Text(String(format: "%+.1f", model.controls.bias))
                                .font(Studio.caption.monospacedDigit()).foregroundStyle(Color.signal)
                                .frame(width: 44, height: 44).background(Studio.overPhoto, in: Circle())
                        }
                    }
                    .accessibilityLabel("Exposure compensation")
                    .accessibilityValue(String(format: "%.1f EV", model.controls.bias))
                    .disabled(model.busy || model.countdown != nil)
                    .padding(.trailing, 4)
                }
            }
        }
    }

    private var guidance: some View {
        Group {
            if model.selecting { Text("Lift on a subject to lock") }
            else if let hint = model.hint { Text(hint).accessibilityAddTraits(.updatesFrequently) }
            else if model.countdown != nil { Text("Tap shutter to cancel") }
            else if introduction {
                HStack(spacing: Studio.gap) {
                    Button { help = true; introduced = true } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "questionmark.circle").foregroundStyle(Color.signal)
                            Text(model.mode.instruction).font(.footnote.weight(.medium))
                                .lineLimit(2).minimumScaleFactor(0.75).multilineTextAlignment(.leading)
                        }.frame(maxWidth: .infinity, minHeight: Studio.touch, alignment: .leading)
                    }.accessibilityHint("How to use Photo, Coach and Guide")
                    Button { introduced = true } label: { ToolIcon(name: "xmark") }
                        .accessibilityLabel("Dismiss introduction")
                }
            } else if lensesBelow {
                lensControls
            } else if model.analysisFailed { Text("Analysis unavailable") }
            else if model.settingPending { Text("Checking camera…") }
            else if let proposal = model.suggestion, !exposureOpen {
                CapturePrompt(proposal: proposal, model: model)
            } else if model.mode == .guide { GuidePanel(model: model) }
            else if model.coaching { CoachVerdict(model: model) }
        }
        .buttonStyle(.plain)
        .font(Studio.cue)
        .multilineTextAlignment(.center)
        .padding(.horizontal, Studio.gutter)
        .frame(maxWidth: .infinity).frame(height: 66)
        .animation(Studio.motion(reduced), value: model.hint)
    }

    private var controls: some View {
        rail {
            Button {
                if model.recent == nil { picking = true } else { model.openRecent() }
            } label: {
                if let recent = model.recent?.thumbnail {
                    Image(decorative: recent, scale: 1).resizable().scaledToFill()
                        .frame(width: 46, height: 46).clipShape(RoundedRectangle(cornerRadius: 9))
                } else {
                    Image(systemName: "photo.on.rectangle").font(.title3)
                        .frame(width: 46, height: 46)
                        .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if saveConfirmed {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.headline).foregroundStyle(.black, Color.signal)
                        .background(.black, in: Circle()).offset(x: 5, y: 5)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .animation(Studio.motion(reduced), value: saveConfirmed)
            .accessibilityValue(saveConfirmed ? model.saveNotice : "")
            .accessibilityLabel(model.recent == nil ? "Choose photo" : "Edit last saved photo")
            .disabled(model.busy || model.hasPending || model.countdown != nil)
            Spacer(minLength: 0)
            shutter
            Spacer(minLength: 0)
            Group {
                if hardware.canSwitch {
                    Button(action: model.switchCamera) {
                        Image(systemName: "arrow.triangle.2.circlepath").font(.title2.weight(.medium))
                            .frame(width: 46, height: 46).background(.white.opacity(0.09), in: Circle())
                    }
                    .accessibilityLabel("Switch camera")
                    .accessibilityValue(model.controls.front ? "Front" : "Rear")
                    .disabled(model.busy || model.hasPending || model.zooming || model.countdown != nil || model.settingPending)
                } else { Color.clear }
            }.frame(width: 46, height: 46)
        }
        .buttonStyle(.plain)
        .padding(landscape ? .vertical : .horizontal, landscape ? 22 : 34)
        .frame(width: landscape ? 94 : nil, height: landscape ? nil : 86)
    }

    private var shutter: some View {
        let ready = GuideDisplay(model).ready
        return Button {
            #if DEBUG
            if model.testing { reviewingFile = false; importing = true; return }
            #endif
            exposureOpen = false
            model.shutter()
        } label: {
            ZStack {
                Circle().strokeBorder(ready ? Color.signal : .paper, lineWidth: 3)
                if model.busy { ProgressView() }
                else if model.countdown != nil {
                    RoundedRectangle(cornerRadius: 6).fill(Color.signal).frame(width: 26, height: 26)
                } else {
                    Circle().fill(Color.paper).padding(7)
                    if model.testing && !StudioFixture.camera {
                        Image(systemName: "photo").font(.title2).foregroundStyle(.black)
                    }
                }
            }.frame(width: 78, height: 78).contentShape(Circle())
                .animation(Studio.motion(reduced), value: ready)
        }
        .disabled(!model.canShoot && !model.testing)
        .opacity(model.canShoot || model.busy || model.testing ? 1 : 0.5)
        .accessibilityLabel(model.testing ? "Open test image" : model.countdown == nil ? "Take photo" : "Cancel timer")
    }

    private var modes: some View {
        rail {
            ForEach(CameraMode.allCases, id: \.self) { mode in
                Button { model.mode = mode } label: {
                    SectionTitle(title: mode.rawValue, selected: model.mode == mode)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(model.mode == mode ? .isSelected : [])
            }
        }
        .frame(maxWidth: landscape ? 72 : 300, maxHeight: landscape ? 202 : 46)
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 18).onEnded { gesture in
            guard !model.busy, model.countdown == nil else { return }
            model.mode = model.mode.swiped(gesture.translation)
        })
        .sensoryFeedback(.selection, trigger: model.mode) { _, _ in model.preferences.haptics }
        .disabled(model.busy || model.countdown != nil)
    }
}

private struct ZoomStrip: View {
    let model: CameraViewModel
    let hardware: CameraControls
    let floating: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let scale = hardware.scale
        let value = hardware.zoom
        let between = !scale.presets.contains { abs($0 - value) < 0.01 }
        ViewThatFits(in: .horizontal) {
            lenses(scale, value, between).fixedSize(horizontal: true, vertical: false)
            ScrollView(.horizontal) { lenses(scale, value, between) }.scrollIndicators(.hidden)
        }
        .frame(height: Studio.touch)
        .background { if floating { Capsule().fill(Studio.overPhoto).padding(.vertical, 3) } }
        .animation(Studio.motion(reduced), value: between)
    }

    private func lenses(_ scale: ZoomScale, _ value: Double, _ between: Bool) -> some View {
        HStack(spacing: 0) {
            if between {
                Text(label(scale.displayed(value))).foregroundStyle(Color.signal)
                    .padding(.horizontal, Studio.gap).monospacedDigit()
                    .accessibilityLabel("Current zoom \(label(scale.displayed(value)))")
            }
            ForEach(scale.presets, id: \.self) { factor in
                let active = abs(factor - value) < 0.01
                Button { model.zoom(to: factor, ramp: true) } label: {
                    Text(label(scale.displayed(factor)))
                        .font(.footnote.weight(active ? .bold : .medium)).monospacedDigit()
                        .foregroundStyle(active ? Color.signal : .paper)
                        .frame(minWidth: Studio.touch, minHeight: Studio.touch)
                        .background { if active { Circle().fill(.white.opacity(0.17)).padding(6) } }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Zoom to " + label(scale.displayed(factor)))
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }.font(Studio.caption)
    }

    private func label(_ zoom: Double) -> String {
        zoom.formatted(.number.precision(.fractionLength(0...2))) + "×"
    }
}
