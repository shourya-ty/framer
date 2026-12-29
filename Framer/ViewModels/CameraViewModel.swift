import AVFoundation
import SwiftUI
import PhotosUI

@MainActor
@Observable
final class CameraViewModel {
    let preview: AVCaptureVideoPreviewLayer
    private let camera: CameraService
    private(set) var status: CameraStatus = .stopped {
        didSet {
            if status != .running {
                controlsFullscreen = false
                settingTask?.cancel()
                pendingBias = nil
                settingPending = false
                cancelTimer()
                zoomTask?.cancel()
                zooming = false
            }
            refreshAnalysis()
        }
    }
    var mode = CameraMode.coach {
        didSet {
            guard oldValue != mode else { return }
            guide = GuideSession()
            dismissedSettings = false
            refreshAnalysis()
        }
    }
    var coaching: Bool { mode == .coach }
    private let evaluator = PhotoEvaluator()
    private var evaluationTask: Task<Void, Never>?
    private var evaluationExpiry: Task<Void, Never>?
    private var verdictFilter = VerdictFilter()
    private(set) var guide = GuideSession()
    private(set) var budget = AssessmentBudget()
    private(set) var discovery: Discovery?
    private(set) var verdict: PhotoAssessment?
    var choices: [Opportunity] { discovery?.choices ?? [] }
    var target: FramingTarget? { guide.target }
    var alignment: GuideMatch { guide.alignment }
    private(set) var captureAdvice = CaptureAdviceFilter()
    private(set) var pendingBias: Float?
    private(set) var settingPending = false
    private(set) var undoChange: CameraChange?
    private var settingTask: Task<Void, Never>?
    private var userFocused = false
    private var dismissedSettings = false
    var suggestion: CaptureProposal? {
        guard preferences.captureSuggestions, !testing, !zooming, !settingPending, !dismissedSettings, undoChange == nil,
              status == .running, coaching || guide.phase == .ready else { return nil }
        guard let offer = captureAdvice.offer, offer.stillApplies(to: raw) else { return nil }
        return offer
    }
    var ready: Bool {
        guide.phase == .ready && !zooming && !testing && !settingPending && suggestion == nil
            && !controls.device.adjusting && (!preferences.captureSuggestions || !captureAdvice.checking || dismissedSettings || undoChange != nil)
    }
    var suggestedZoom: Double? {
        guard let target, !testing, !zooming, controls.canReach(target),
              alignment.cue == .tighter || alignment.cue == .wider ||
                (alignment.cue == .lost && controls.zoom > target.desiredZoom * 1.045)
        else { return nil }
        return target.desiredZoom
    }
    private(set) var checking = false
    var diagnostics = false
    var compareBoxes = false
    var selecting = false
    private let defaults: UserDefaults
    var preferences: CameraPreferences {
        didSet {
            if preferences != oldValue { preferences.write(to: defaults) }
            if oldValue.aspect != preferences.aspect || (controls.front && oldValue.mirror != preferences.mirror) {
                framingChanged()
            } else if oldValue.captureSuggestions != preferences.captureSuggestions {
                refreshAnalysis()
            }
        }
    }
    var grid: Bool { preferences.grid }
    private(set) var orientation = CameraOrientation.portrait
    var geometry: CameraGeometry {
        CameraGeometry(orientation: orientation, angles: controls.angles,
                       mirrored: controls.front && controls.canMirror && preferences.mirror, aspect: preferences.aspect)
    }
    private(set) var controlsFullscreen = false
    private(set) var outputReady = false
    var explaining = false

    func resetPreferences() {
        preferences = CameraPreferences.reset(in: defaults)
        mode = preferences.startingMode
    }

    func rotate(_ value: CameraOrientation) {
        guard value != orientation else { return }
        orientation = value
        framingChanged()
    }

    private func framingChanged() {
        // Registration supports translation and zoom, never a rotated or
        // differently cropped reference. Forget skipped patches as well.
        if !testing {
            guide = GuideSession()
            dismissedSettings = false
            if case .focus = undoChange?.to { undoChange = nil }
            if status == .running { configurePreview() }
            refreshAnalysis()
        }
    }

    private func configurePreview() {
        if !geometry.apply(to: preview.connection) { status = .failed("Camera orientation unavailable.") }
    }

    func observeReadiness() async {
        for await ready in camera.hardware.readiness { outputReady = ready }
    }

    func observeHardware() async {
        for await fullscreen in camera.hardware.fullscreen { controlsFullscreen = fullscreen }
    }
    var viewport = CGSize.zero { didSet { if oldValue != viewport { refreshAnalysis() } } }
    private(set) var scene: SceneObservation?
    private(set) var raw: [Placement] = []
    private(set) var tracker = SubjectTracker()
    private(set) var advice: Recommendation?
    private(set) var level: Double?
    private(set) var rate: Double?
    private(set) var analysisFailed = false
    private(set) var hint: String?
    private var filter = GuidanceFilter()
    private var lastSignature: SceneSignature?
    private var expiry: Task<Void, Never>?
    private var hintTask: Task<Void, Never>?
    private let analyzer = CompositionAnalyzer()
    private let engine = RecommendationEngine()

    private(set) var controls = CameraControls()
    private(set) var zooming = false
    var flash: AVCaptureDevice.FlashMode = .off {
        didSet {
            if oldValue != flash && status == .running && !settingPending { _ = invalidateSettings(enabled: true) }
        }
    }
    var timerSeconds = 0
    private(set) var countdown: Int?
    private var timerTask: Task<Void, Never>?
    private var zoomTask: Task<Void, Never>?
    private var zoomRevision = 0
    private var exposureRevision = 0
    private(set) var busy = false
    private(set) var photo: ReviewPhoto?
    private(set) var recent: RecentPhoto?
    private(set) var originalState = OriginalState.unsaved
    private(set) var file: CapturedFile?
    private let decoder = ReviewWorker()
    private let library: any PhotoWriting
    private(set) var importing = false
    private var importTask: Task<Void, Never>?
    private var importID: UUID?
    private(set) var shutterCount = 0
    private(set) var timing = ""
    private let startTime = ProcessInfo.processInfo.systemUptime
    var canShoot: Bool {
        active && !busy && !importing && file == nil && photo == nil && !testing && !zooming &&
            status == .running && message == nil && !explaining && frameMatches && (outputReady || countdown != nil)
    }
    private var frameMatches: Bool {
        viewport.height > 0 && abs(viewport.width - geometry.ratio * viewport.height) < 2
    }
    var needsLibrarySettings = false
    var message: String? { didSet { if message == nil { needsLibrarySettings = false } } }
    private var active = false
    private var revision = 0

    #if DEBUG
    private(set) var testImage: TestImage?
    var testing: Bool { testImage != nil }
    #else
    var testing: Bool { false }
    #endif
    #if DEBUG && targetEnvironment(simulator)
    private var launchingSample = true
    #else
    private let launchingSample = false
    #endif

    init(defaults: UserDefaults = .standard, library: any PhotoWriting = PhotoLibraryWriter()) {
        self.library = library
        self.defaults = defaults
        let values = CameraPreferences.read(from: defaults)
        preferences = values
        camera = CameraService()
        preview = AVCaptureVideoPreviewLayer()
        camera.bindPreview(preview)
        preview.videoGravity = .resizeAspectFill
        mode = values.startingMode
    }

    func observe() async {
        for await state in camera.statuses {
            guard active, photo == nil, !testing else { continue }
            if state == .running {
                let startRevision = revision
                let capabilities = await camera.controls()
                guard startRevision == revision, active, photo == nil, !testing else { continue }
                controls = capabilities
                if let undoChange, !undoChange.matches(controls) { self.undoChange = nil }
                if !controls.flashModes.contains(flash) { flash = .off }
                guard geometry.apply(to: preview.connection) else {
                    status = .failed("Camera orientation unavailable.")
                    continue
                }
                if timing.isEmpty { timing = elapsed("Start", since: startTime) }
            }
            status = state
        }
    }

    func observeLenses() async {
        for await _ in camera.lensChanges {
            guard status == .running else { continue }
            refreshAnalysis()
            let latest = await camera.controls()
            guard status == .running else { continue }
            let requested = controls.zoom
            controls = latest
            if let undoChange, !undoChange.matches(latest) { self.undoChange = nil }
            if zooming { controls.zoom = requested }
            if !controls.flashModes.contains(flash) { flash = .off }
            refreshAnalysis()
        }
    }

    func background() {
        guide = GuideSession()
        timerSeconds = 0
        flash = .off
        undoChange = nil
        dismissedSettings = false
        userFocused = false
        Task { await camera.resetOnNextStart() }
    }

    func update(active: Bool) {
        self.active = active
        revision += 1
        let current = revision
        let start = active && photo == nil && file == nil && !testing && !launchingSample
        status = .stopped
        Task { await camera.setActive(start, revision: current) }
    }

    private func refreshAnalysis() {
        let enabled = mode.analyzes && status == .running && !testing && !zooming && frameMatches && !settingPending
        let size = viewport
        let frame = geometry
        camera.settings.withLock { $0.invalidate(viewport: size, enabled: enabled, geometry: frame) }
        expiry?.cancel()
        selecting = false
        clear()
        hintTask?.cancel()
        hint = nil
        #if DEBUG
        if mode.analyzes, let image = testImage, active, photo == nil {
            guide.restoreStill()
            apply(image.observation, time: ProcessInfo.processInfo.systemUptime)
            assess(image.image, source: image.observation.imageSize)
        }
        #endif
    }

    private func clear() {
        resetAssessment()
        filter = GuidanceFilter()
        tracker = SubjectTracker()
        lastSignature = nil
        scene = nil
        raw = []
        advice = nil
        level = nil
        rate = nil
        analysisFailed = false
    }

    func observeAnalysis() async {
        for await result in camera.analysis {
            let now = ProcessInfo.processInfo.systemUptime
            guard camera.settings.withLock({ $0.accepts(result, now: now) }) else { continue }
            expiry?.cancel()
            guard let observation = result.observation else {
                clear()
                analysisFailed = true
                continue
            }
            let moving = lastSignature.map { result.signature?.differs(from: $0, motion: true) == true } ?? false
            let cut = lastSignature.map { result.signature?.differs(from: $0) == true } ?? false
            if cut { dismissedSettings = false }
            if cut || (scene != nil && scene?.imageSize != observation.imageSize) {
                let locked = tracker.locked
                clear()
                if locked { showHint("Scene changed · Lock released") }
            }
            lastSignature = result.signature
            analysisFailed = false
            rate = result.frequency
            apply(observation, time: result.completed)
            if moving && (target == nil || guide.phase == .ready || guide.phase == .refining) {
                // Discard work started on a different view. Keep the pinned
                // matcher running while the photographer follows a cue.
                resetAssessment()
            } else if let snapshot = result.snapshot {
                let visible = CoordinateConverter(upright: observation.imageSize, viewport: viewport)?.visible ?? .frame
                assess(snapshot, source: visible.pixels(in: observation.imageSize).size)
            }
            // Missing frames must not extend the lifetime of a stale lock.
            let remaining = tracker.current == nil ? 1.25 : tracker.tuning.maximumGap - (now - tracker.lastSeen)
            expiry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(max(0, remaining))) } catch { return }
                guard let self else { return }
                if self.tracker.locked { self.showHint("Subject lost · Lock released") }
                self.clear()
            }
        }
    }

    private func apply(_ observation: SceneObservation, time: Double) {
        scene = observation
        raw = analyzer.analyze(observation, viewport: testing ? observation.imageSize : viewport).subjects
        let wasLocked = tracker.locked
        let switches = tracker.switches
        let hadSubject = tracker.current != nil
        tracker.update(raw, time: time, scorer: analyzer.scorer)
        if wasLocked && !tracker.locked { showHint("Subject lost · Lock released") }
        if switches != tracker.switches || wasLocked != tracker.locked || (hadSubject && tracker.current == nil) {
            filter = GuidanceFilter()
            if coaching { resetAssessment() }
        }
        updateGuidance()
    }

    private func updateGuidance() {
        let visible = tracker.misses == 0 ? tracker.current : nil
        let composition = Composition(subjects: visible.map { [$0] } ?? [], horizon: scene?.horizon)
        if testing {
            advice = engine.best(for: composition)
            level = composition.horizon?.clockwiseDegrees
        } else {
            (advice, level) = filter.update(composition, engine: engine)
        }
    }

    func lockSubject(at point: CGPoint) {
        guard coaching, !zooming else { return }
        guard tracker.select(at: point, in: raw, time: ProcessInfo.processInfo.systemUptime) else {
            showHint("Hold on a detected subject")
            return
        }
        hint = nil
        resetAssessment()
        filter = GuidanceFilter()
        updateGuidance()
        #if DEBUG
        if let testImage { assess(testImage.image, source: testImage.observation.imageSize) }
        #endif
    }

    func releaseSubject() {
        tracker.release()
        resetAssessment()
        if testing {
            tracker.lose()
            tracker.update(raw, time: ProcessInfo.processInfo.systemUptime)
            updateGuidance()
        }
        #if DEBUG
        if let testImage { assess(testImage.image, source: testImage.observation.imageSize) }
        #endif
        showHint("Subject lock released")
    }

    private func resetAssessment() {
        captureAdvice = CaptureAdviceFilter()
        evaluationTask?.cancel()
        evaluationTask = nil
        evaluationExpiry?.cancel()
        checking = false
        discovery = nil
        verdict = nil
        guide.invalidate()
        verdictFilter = VerdictFilter()
        camera.settings.withLock { $0.nextAssessment = 0 }
    }

    func select(_ choice: Opportunity) {
        guard mode == .guide, target == nil else { return }
        resetAssessment()
        guide.pin(choice, zoom: controls.zoom)
    }

    func endGuide() {
        dismissedSettings = false
        guide.skip()
        resetAssessment()
        #if DEBUG
        if let testImage { assess(testImage.image, source: testImage.observation.imageSize) }
        #endif
    }

    private func assess(_ image: CGImage, source: CGSize) {
        guard mode.analyzes, evaluationTask == nil, !settingPending else { return }
        let generation = camera.settings.withLock { state in
            state.nextAssessment = .infinity
            return state.generation
        }
        let started = ProcessInfo.processInfo.systemUptime
        let primary = tracker.misses == 0 ? tracker.current : nil
        var subjects = SubjectTracker.candidates(raw)
        if let primary, target == nil {
            if let index = subjects.indices.max(by: {
                (primary.affinity(to: subjects[$0]) ?? 0) < (primary.affinity(to: subjects[$1]) ?? 0)
            }), primary.affinity(to: subjects[index]) != nil { subjects.remove(at: index) }
            subjects.insert(primary, at: 0)
        }
        checking = true
        let mode = mode, target = testing ? nil : target, zoom = controls.zoom, limit = budget.crops
        let optics = testing ? GuideOptics.preview : GuideOptics(
            zoom: zoom, bounds: controls.scale.bounds, presets: controls.scale.presets)
        evaluationTask = Task { [self] in
            let result = await evaluator.evaluate(image: image, subjects: subjects, source: source,
                                                  mode: mode, budget: limit, target: target, zoom: zoom, optics: optics)
            guard !Task.isCancelled else { return }
            let latest = !testing && result?.evidence != nil ? await camera.controls() : nil
            guard !Task.isCancelled else { return }
            checking = false
            evaluationTask = nil
            guard camera.settings.withLock({ $0.generation == generation }) else { return }
            let duration = ProcessInfo.processInfo.systemUptime - started
            if target == nil { budget.completed(in: duration) }
            let delay = target == nil ? budget.interval : 0.35
            camera.settings.withLock { $0.nextAssessment = started + delay }
            guard testing || duration < (target == nil ? 2.5 : 0.65) else {
                resetAssessment()
                camera.settings.withLock { $0.nextAssessment = started + delay }
                return
            }
            switch result {
            case .discovery(let result):
                discovery = result
                if mode == .guide {
                    guide.consider(result.choices, zoom: zoom, still: testing)
                    if self.target != nil { camera.settings.withLock { $0.nextAssessment = 0 } }
                } else if testing {
                    verdict = result.original
                } else {
                    verdictFilter.update(result.original)
                    verdict = verdictFilter.current
                    considerSettings(result.captureEvidence, latest: latest)
                }
            case .alignment(let match, let evidence):
                guide.observe(match)
                considerSettings(evidence, latest: latest)
            case nil: resetAssessment(); return
            }
            evaluationExpiry?.cancel()
            if !testing {
                evaluationExpiry = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(delay * 2 + 0.6)) } catch { return }
                    self?.resetAssessment()
                }
            }
        }
    }

    private func showHint(_ text: String) {
        hintTask?.cancel()
        hint = text
        hintTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1.6)) } catch { return }
            self?.hint = nil
        }
    }

    #if DEBUG
    func loadReview(_ url: URL?) {
        guard !busy else { return }
        busy = true
        cancelTimer()
        Task {
            defer { busy = false }
            do {
                let sample = try await ReviewWorker().sample(url)
                originalState = .unsaved
                file = CapturedFile(data: sample.original, before: nil)
                photo = sample
            } catch { message = error.localizedDescription }
            #if targetEnvironment(simulator)
            launchingSample = false
            #endif
            update(active: active)
        }
    }

    func loadImage(_ url: URL?) {
        guard !busy else { return }
        cancelTimer()
        busy = true
        Task {
            defer { busy = false }
            do {
                testImage = try await camera.loadTestImage(url)
                guide = GuideSession()
                if mode == .photo { mode = .coach }
            } catch { message = error.localizedDescription }
            #if targetEnvironment(simulator)
            launchingSample = false
            #endif
            update(active: active)
        }
    }

    func returnToCamera() {
        guide = GuideSession()
        testImage = nil
        update(active: active)
    }
    #endif

    func focus(at point: CGPoint) {
        guard status == .running, !busy, controls.canMeterOrFocus, frameMatches else { return }
        userFocused = true
        if case .focus = undoChange?.to { undoChange = nil }
        if !settingPending { _ = invalidateSettings(enabled: true) }
        guard let normalized = CameraGeometry.normalized(point, in: CGRect(origin: .zero, size: viewport)),
              let layer = CameraGeometry.layerPoint(normalized, in: preview.bounds) else { return }
        let target = preview.captureDevicePointConverted(fromLayerPoint: layer)
        let generation = camera.settings.withLock { $0.generation }
        Task {
            do { try await camera.focus(at: target, generation: generation) }
            catch { message = error.localizedDescription }
        }
    }

    func zoom(to factor: Double, ramp: Bool) {
        guard status == .running, !busy, countdown == nil else { return }
        let target = controls.scale.clamped(factor)
        guard abs(target - controls.zoom) > 0.0001 else { return }
        if !zooming {
            zooming = true
            refreshAnalysis()
        }
        controls.zoom = target
        zoomRevision += 1
        let request = zoomRevision
        zoomTask?.cancel()
        zoomTask = Task {
            do {
                let actual = try await camera.zoom(to: target, ramp: ramp, request: request)
                // Wait out frames that entered the camera pipeline during a zoom.
                try await Task.sleep(for: .milliseconds(140))
                if let actual { controls.zoom = actual }
            } catch is CancellationError { return }
            catch {
                let latest = await camera.controls()
                guard !Task.isCancelled else { return }
                controls.zoom = latest.zoom
                message = error.localizedDescription
            }
            guard !Task.isCancelled else { return }
            zooming = false
            refreshAnalysis()
        }
    }

    private func considerSettings(_ evidence: CaptureEvidence?, latest: CameraControls?) {
        guard preferences.captureSuggestions, let latest, let evidence, !testing, !settingPending, status == .running,
              latest.device.id == controls.device.id else {
            captureAdvice = CaptureAdviceFilter()
            return
        }
        controls = latest
        if let undoChange, !undoChange.matches(latest) { self.undoChange = nil }
        var point: CGPoint?
        if let focus = latest.device.focusPoint, viewport.width > 0, viewport.height > 0 {
            let local = preview.layerPointConverted(fromCaptureDevicePoint: focus)
            point = CameraGeometry.normalized(local, in: preview.bounds)
        }
        captureAdvice.update(evidence, camera: latest.captureHardware(visibleFocus: point, flash: flash),
                             userFocused: userFocused)
    }

    private func invalidateSettings(enabled: Bool) -> Int {
        resetAssessment()
        guide.recheckSettings()
        let size = viewport
        let allow = enabled && mode.analyzes && status == .running && !testing && !zooming && frameMatches
        let frame = geometry
        return camera.settings.withLock {
            $0.invalidate(viewport: size, enabled: allow, geometry: frame)
            return $0.generation
        }
    }

    func keepSettings() {
        dismissedSettings = true
    }

    func applySuggestion(_ shown: CaptureProposal) {
        guard let proposal = suggestion, proposal.supported, !busy, countdown == nil,
              proposal.camera.lensID == shown.camera.lensID, proposal.adjustment == shown.adjustment else { return }
        let change: CameraChange
        switch proposal.adjustment {
        case .bias(let value):
            change = CameraChange(lensID: proposal.camera.lensID, from: .bias(proposal.camera.bias), to: .bias(value))
        case .focus(let point):
            guard let prior = controls.device.focusPoint, viewport.width > 0, viewport.height > 0 else { return }
            guard let layer = CameraGeometry.layerPoint(point, in: preview.bounds) else { return }
            let converted = preview.captureDevicePointConverted(fromLayerPoint: layer)
            change = CameraChange(lensID: proposal.camera.lensID, from: .focus(prior), to: .focus(converted))
        }
        guard change.allowed(on: controls) else { return }
        adjust(change.to, change: change)
    }

    func undoAdjustment() {
        guard let change = undoChange, change.allowed(on: controls), !settingPending else { return }
        adjust(change.to, change: change, restoring: true)
    }

    func expose(_ value: Float) {
        guard value.isFinite else { return }
        let bounds = controls.exposure
        let requested = min(bounds.upperBound, max(bounds.lowerBound, value))
        adjust(.bias(requested), change: nil)
    }

    private func adjust(_ setting: CaptureAdjustment, change: CameraChange?, restoring: Bool = false) {
        guard status == .running, !testing, !busy, !zooming, countdown == nil else { return }
        settingTask?.cancel()
        exposureRevision += 1
        let request = exposureRevision
        if case .bias(let value) = setting { pendingBias = value }
        settingPending = true
        let generation = invalidateSettings(enabled: false)
        settingTask = Task {
            let actual: CameraControls
            var failed = false
            do {
                actual = try await camera.configureCapture(setting, change: change,
                                                          generation: generation, request: request)
            } catch {
                guard !Task.isCancelled else { return }
                actual = await camera.controls()
                failed = true
            }
            guard !Task.isCancelled, request == exposureRevision else { return }
            pendingBias = nil
            settingPending = false
            let stillCurrent = camera.settings.withLock { $0.generation == generation }
            if !stillCurrent {
                // A mode change may have reopened sampling while the setter
                // completed. Refresh from the active lens, never an old task.
                let updated = await camera.controls()
                guard request == exposureRevision, !Task.isCancelled, status == .running else { return }
                if !zooming { controls = updated }
                refreshAnalysis()
                if let change, change.reversed.matches(updated) {
                    undoChange = restoring ? nil : change.reversed
                }
                return
            }
            controls = actual
            if failed {
                if let undoChange, !undoChange.matches(actual) { self.undoChange = nil }
                showHint("Check the current camera settings")
            } else {
                undoChange = restoring ? nil : change?.reversed
                dismissedSettings = true
            }
            _ = invalidateSettings(enabled: true)
        }
    }

    func shutter() {
        if countdown != nil { cancelTimer(); return }
        guard canShoot else { return }
        guard timerSeconds > 0 else { capture(); return }
        countdown = timerSeconds
        timerTask = Task {
            while let remaining = countdown {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                if remaining == 1 {
                    countdown = nil
                    guard canShoot else {
                        showHint("Camera unavailable · Timer cancelled")
                        return
                    }
                    capture()
                    return
                }
                countdown = remaining - 1
            }
        }
    }

    private func cancelTimer() {
        timerTask?.cancel()
        timerTask = nil
        countdown = nil
    }

    func switchCamera() {
        guard active, status == .running, !busy, !importing, !zooming, controls.canSwitch, countdown == nil, !settingPending else { return }
        busy = true
        status = .stopped
        guide = GuideSession()
        controls = CameraControls()
        userFocused = false
        undoChange = nil
        dismissedSettings = false
        flash = .off
        Task {
            defer { busy = false }
            do { try await camera.switchCamera() }
            catch {
                message = error.localizedDescription
                update(active: active)
            }
        }
    }

    private func elapsed(_ label: String, since start: Double) -> String {
        label + String(format: " %.0f ms", (ProcessInfo.processInfo.systemUptime - start) * 1000)
    }

    private func capture() {
        guard canShoot else { return }
        let intent = PhotoIntent(guided: target != nil, idea: target?.item.idea)
        let frame = geometry, behavior = preferences.behavior, flash = flash
        let start = ProcessInfo.processInfo.systemUptime
        busy = true
        shutterCount += 1
        Task {
            do {
                var captured = try await camera.capture(flash: flash, geometry: frame)
                captured.intent = intent
                captured.geometry = frame
                await receive(captured, behavior: behavior, start: start)
            } catch {
                busy = false
                message = error.localizedDescription
            }
        }
    }

    func receive(_ captured: CapturedFile, behavior: CaptureBehavior, start: Double) async {
        guard file == nil else { return }
        busy = true
        defer { busy = false }
        let request = captured.submittedAt.map { String(format: "Request %.0f ms · ", ($0 - start) * 1000) } ?? ""
        timing = request + elapsed("Shot", since: start)
        guide = GuideSession()
        dismissedSettings = false
        originalState = .unsaved
        file = captured
        if behavior.opensReview { update(active: active) }
        else { refreshAnalysis() }

        // Keep one owner until both operations finish, even if Photos
        // commits before ImageIO has produced the review preview.
        if behavior.automatic {
            guard originalState.begin() else { return }
            async let writing = write(captured, choice: .original, automatic: behavior)
            if behavior.opensReview { await showReview(captured, start: start) }
            await writing
        } else {
            await showReview(captured, start: start)
        }
    }

    private func showReview(_ captured: CapturedFile, start: Double) async {
        do {
            photo = try await decoder.decode(captured)
            timing += " · " + elapsed("Review", since: start)
        } catch {
            // Retain the bytes even if ImageIO cannot make a preview.
            message = "Preview unavailable. You can still keep the full original."
        }
    }

    func save(_ choice: SaveChoice) {
        guard let file, !busy, originalState != .saving else { return }
        if choice.includesOriginal && !originalState.begin() { return }
        busy = true
        Task {
            defer { busy = false }
            await write(file, choice: choice, automatic: nil)
        }
    }

    private func write(_ file: CapturedFile, choice: SaveChoice, automatic: CaptureBehavior?) async {
        let start = ProcessInfo.processInfo.systemUptime
        do {
            recent = try await library.save(file, choice: choice)
            if choice.includesOriginal { originalState.complete(success: true) }
            timing += " · " + elapsed("Save", since: start)
            if automatic == .quick {
                self.file = nil
                showHint("Original saved")
                if active && status != .running { update(active: true) }
            } else if automatic == nil {
                closeReview()
            }
        } catch {
            if choice.includesOriginal { originalState.complete(success: false) }
            if case CameraError.libraryDenied = error { needsLibrarySettings = true }
            if automatic == .quick {
                update(active: active)
                await showReview(file, start: start)
            }
            message = "Couldn’t save. " + error.localizedDescription
        }
    }

    func retake() {
        guard !busy else { return }
        closeReview()
    }

    private func closeReview() {
        guide = GuideSession()
        photo = nil
        file = nil
        originalState = .unsaved
        dismissedSettings = false
        update(active: active)
    }

    func openRecent() {
        guard let recent else { return }
        loadExisting { recent.file }
    }

    func pick(_ item: PhotosPickerItem) {
        loadExisting {
            guard let data = try await item.loadTransferable(type: Data.self) else { throw EditError.unsupported }
            return CapturedFile(data: data, before: nil)
        }
    }

    func loadExisting(_ load: @escaping @Sendable () async throws -> CapturedFile) {
        guard !busy, photo == nil, file == nil else { return }
        cancelTimer()
        cancelImport()
        let id = UUID()
        importID = id
        importing = true
        importTask = Task {
            defer {
                if importID == id {
                    importing = false
                    importTask = nil
                    importID = nil
                }
            }
            do {
                let incoming = try await load()
                try Task.checkCancellation()
                let decoded = try await decoder.decode(incoming, imported: true)
                guard importID == id, !Task.isCancelled else { return }
                timing = "Existing photo"
                originalState = .existing
                file = incoming
                photo = decoded
                update(active: active)
            } catch {
                guard importID == id, !Task.isCancelled, !(error is CancellationError) else { return }
                message = "Couldn’t open this photo. Choose a JPEG, HEIF or PNG. For iCloud photos, check your connection and try again."
            }
        }
    }

    func cancelImport() {
        importTask?.cancel()
        importTask = nil
        importID = nil
        importing = false
    }
}
