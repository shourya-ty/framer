import AVFoundation
import SwiftUI

@MainActor
@Observable
final class CameraViewModel {
    let preview: AVCaptureVideoPreviewLayer
    private let camera: CameraService
    private(set) var status: CameraStatus = .stopped {
        didSet { refreshAnalysis() }
    }
    var coaching = true { didSet { refreshAnalysis() } }
    var showBoxes = true
    var diagnostics = false
    var viewport = CGSize.zero { didSet { refreshAnalysis() } }
    private(set) var scene: SceneObservation?
    private(set) var composition: Composition?
    private(set) var advice: Recommendation?
    private(set) var level: Double?
    private(set) var rate: Double?
    private(set) var analysisFailed = false
    private var generation = 0
    private var filter = GuidanceFilter()
    private var expiry: Task<Void, Never>?
    private let analyzer = CompositionAnalyzer()
    private let engine = RecommendationEngine()
    #if DEBUG
    private(set) var testImage: TestImage?
    var testing: Bool { testImage != nil }
    #else
    var testing: Bool { false }
    #endif
    var grid = true
    var busy = false
    var photo: ReviewPhoto?
    var message: String?
    #if DEBUG && targetEnvironment(simulator)
    private var launchingSample = true
    #else
    private let launchingSample = false
    #endif
    private var active = false
    private var revision = 0

    init() {
        camera = CameraService()
        preview = AVCaptureVideoPreviewLayer()
        camera.bindPreview(preview)
        preview.videoGravity = .resizeAspectFill
    }

    func observe() async {
        for await state in camera.statuses {
            guard active, photo == nil, !testing else { continue }
            status = state
            if state == .running, let link = preview.connection, link.isVideoRotationAngleSupported(90) {
                link.videoRotationAngle = 90
            }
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
        generation += 1
        let config = AnalysisSettings(viewport: viewport,
                                      enabled: coaching && status == .running && !testing && viewport != .zero,
                                      generation: generation)
        camera.settings.withLock { $0 = config }
        expiry?.cancel()
        clear()
        #if DEBUG
        if coaching, let image = testImage {
            let observation = image.observation
            let result = analyzer.analyze(observation, viewport: observation.imageSize)
            scene = observation
            composition = result
            advice = engine.best(for: result)
            level = observation.horizon?.clockwiseDegrees
        }
        #endif
    }

    private func clear() {
        filter = GuidanceFilter()
        scene = nil
        composition = nil
        advice = nil
        level = nil
        rate = nil
        analysisFailed = false
    }

    func observeAnalysis() async {
        for await result in camera.analysis {
            guard result.generation == generation,
                  ProcessInfo.processInfo.systemUptime - result.completed < 1 else { continue }
            expiry?.cancel()
            guard let observation = result.observation else {
                clear()
                analysisFailed = true
                continue
            }
            analysisFailed = false
            let layout = analyzer.analyze(observation, viewport: viewport)
            composition = layout
            scene = observation
            rate = result.frequency
            (advice, level) = filter.update(layout, engine: engine)
            expiry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(1.25)) } catch { return }
                self?.clear()
            }
        }
    }

    #if DEBUG
    func loadImage(_ url: URL?) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                testImage = try await camera.loadTestImage(url)
            } catch { message = error.localizedDescription }
            #if targetEnvironment(simulator)
            launchingSample = false
            #endif
            update(active: active)
        }
    }

    func returnToCamera() {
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

    func capture() {
        guard !busy, status == .running else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                photo = try await camera.capture()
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
                retake()
            } catch { message = error.localizedDescription }
        }
    }

    func retake() {
        photo = nil
        update(active: active)
    }
}
