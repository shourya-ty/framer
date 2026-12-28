import AVFoundation
import SwiftUI

@MainActor
@Observable
final class CameraViewModel {
    let preview: AVCaptureVideoPreviewLayer
    private let camera: CameraService
    private(set) var status: CameraStatus = .stopped {
        didSet {
            if status != .running {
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
    var ready: Bool { guide.phase == .ready && !zooming && !testing }
    var suggestedZoom: Double? {
        guard let target, !testing, !zooming, controls.scale.bounds.contains(target.desiredZoom),
              alignment.cue == .tighter || alignment.cue == .wider ||
                (alignment.cue == .lost && controls.zoom > target.desiredZoom * 1.045)
        else { return nil }
        return target.desiredZoom
    }
    private(set) var checking = false
    var diagnostics = false
    var compareBoxes = false
    var selecting = false
    var grid = false
    var viewport = CGSize.zero { didSet { refreshAnalysis() } }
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
    var flash: AVCaptureDevice.FlashMode = .off
    var timerSeconds = 0
    private(set) var countdown: Int?
    private var timerTask: Task<Void, Never>?
    private var zoomTask: Task<Void, Never>?
    private var zoomRevision = 0
    private var exposureRevision = 0
    private(set) var busy = false
    private(set) var photo: ReviewPhoto?
    private(set) var recent: CGImage?
    var message: String?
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

    init() {
        camera = CameraService()
        preview = AVCaptureVideoPreviewLayer()
        camera.bindPreview(preview)
        preview.videoGravity = .resizeAspectFill
    }

    func observe() async {
        for await state in camera.statuses {
            guard active, photo == nil, !testing else { continue }
            if state == .running {
                let capabilities = await camera.controls()
                guard active, photo == nil, !testing else { continue }
                controls = capabilities
                if !controls.flashModes.contains(flash) { flash = .off }
                if let link = preview.connection, link.isVideoRotationAngleSupported(90) {
                    link.videoRotationAngle = 90
                }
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
            controls.lens = latest.lens
            controls.scale = latest.scale
            controls.flashModes = latest.flashModes
            if !controls.flashModes.contains(flash) { flash = .off }
            if !zooming { controls.zoom = latest.zoom }
        }
    }

    func update(active: Bool) {
        self.active = active
        revision += 1
        let current = revision
        let start = active && photo == nil && !testing && !launchingSample
        status = .stopped
        Task { await camera.setActive(start, revision: current) }
    }

    private func refreshAnalysis() {
        let enabled = mode.analyzes && status == .running && !testing && !zooming
        let size = viewport
        camera.settings.withLock { $0.invalidate(viewport: size, enabled: enabled) }
        expiry?.cancel()
        selecting = false
        clear()
        hintTask?.cancel()
        hint = nil
        #if DEBUG
        if mode.analyzes, let image = testImage, active {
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
            if cut || (scene != nil && scene?.imageSize != observation.imageSize) {
                let locked = tracker.locked
                clear()
                if locked { showHint("Scene changed · Lock released") }
            }
            lastSignature = result.signature
            analysisFailed = false
            rate = result.frequency
            apply(observation, time: result.completed)
            if moving && (target == nil || ready || guide.phase == .refining) {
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
        guide.skip()
        resetAssessment()
        #if DEBUG
        if let testImage { assess(testImage.image, source: testImage.observation.imageSize) }
        #endif
    }

    private func assess(_ image: CGImage, source: CGSize) {
        guard mode.analyzes, evaluationTask == nil else { return }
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
                }
            case .alignment(let match):
                guide.observe(match)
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
        let target = preview.captureDevicePointConverted(fromLayerPoint: point)
        Task {
            do { try await camera.focus(at: target) }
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

    func expose(_ value: Float) {
        controls.bias = value
        exposureRevision += 1
        let request = exposureRevision
        Task {
            do { try await camera.expose(value, request: request) }
            catch {
                let latest = await camera.controls()
                guard request == exposureRevision else { return }
                controls.bias = latest.bias
                message = error.localizedDescription
            }
        }
    }

    func shutter() {
        if countdown != nil { cancelTimer(); return }
        guard !busy, status == .running, !zooming else { return }
        guard timerSeconds > 0 else { capture(); return }
        countdown = timerSeconds
        timerTask = Task {
            while let remaining = countdown {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                if remaining == 1 {
                    countdown = nil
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

    private func capture() {
        guard !busy, status == .running, active else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                photo = try await camera.capture(flash: flash)
                if mode == .guide { guide.capture() }
                update(active: active)
            } catch { message = error.localizedDescription }
        }
    }

    func save() {
        guard let photo, !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await photo.save()
                recent = photo.preview
                retake()
            } catch { message = error.localizedDescription }
        }
    }

    func retake() {
        guide = GuideSession()
        photo = nil
        update(active: active)
    }
}
