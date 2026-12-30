import AVFoundation
import os

enum CameraError: LocalizedError {
    case unsupported, captureFailed, libraryDenied, settingChanged

    var errorDescription: String? {
        switch self {
        case .settingChanged: "Camera settings changed. Check the preview and try again."
        case .unsupported: "A compatible camera is unavailable."
        case .captureFailed: "Couldn’t take this photo. Please try again."
        case .libraryDenied: "Allow Framer to add photos in Settings, then try saving again."
        }
    }
}

enum CameraStatus: Equatable {
    case stopped, running, denied, interrupted, failed(String)
}

actor CameraService {
    private let queue = DispatchSerialQueue(label: "Framer.session", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    // The preview layer must reference the very same non-Sendable session.
    // Bind it once before activation. All subsequent access is actor-serialized
    // and scoped to the lock. No caller can retrieve the session.
    private lazy var storage = OSAllocatedUnfairLock(uncheckedState: AVCaptureSession())
    private lazy var photos = AVCapturePhotoOutput()
    private var readiness: AVCapturePhotoOutputReadinessCoordinator?
    private lazy var video = AVCaptureVideoDataOutput()
    private let frameQueue = DispatchQueue(label: "Framer.frames", qos: .userInitiated)
    private let processor: FrameProcessor
    nonisolated let analysis: AsyncStream<AnalysisResult>
    nonisolated let settings = OSAllocatedUnfairLock(initialState: AnalysisSettings())
    private var device: AVCaptureDevice?
    private var angles = SensorAngles()
    private var canSwitch = false
    nonisolated let hardware = HardwareControls()
    private lazy var frontCamera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
        ?? AVCaptureDevice.default(.builtInTrueDepthCamera, for: .video, position: .front)
        ?? AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .front)
    private var shot: PhotoCapture?
    private var lensObservation: NSKeyValueObservation?
    enum LensChange: Sendable { case constituent, systemZoom }
    nonisolated let lensChanges: AsyncStream<LensChange>
    private let lensChanged: AsyncStream<LensChange>.Continuation
    private var zoomRevision = 0
    private var exposureRevision = 0
    private var wantsCamera = false
    private var revision = 0
    private var observers: [NSObjectProtocol] = []
    nonisolated let statuses: AsyncStream<CameraStatus>
    private let status: AsyncStream<CameraStatus>.Continuation

    private func prepareSession() -> OSAllocatedUnfairLock<AVCaptureSession> {
        let session = storage
        _ = photos
        _ = video
        return session
    }

    @MainActor func bindPreview(_ layer: AVCaptureVideoPreviewLayer) async {
        let session = await prepareSession()
        session.withLockUnchecked { layer.session = $0 }
    }

    // Front hardware is optional. Don't probe it before the rear preview.
    func discoverFront() -> Bool {
        canSwitch = frontCamera != nil
        return canSwitch
    }

    private lazy var rearDevices: [AVCaptureDevice] = {
        let timing = CameraPerformance.Interval("Rear camera discovery")
        defer { timing.end(.discovery) }
        let types: [AVCaptureDevice.DeviceType] = [
            .builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera
        ]
        let devices = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .back).devices
        return types.compactMap { type in devices.first { $0.deviceType == type } }
    }()

    init() {
        let channel = AsyncStream.makeStream(of: AnalysisResult.self, bufferingPolicy: .bufferingNewest(1))
        analysis = channel.stream
        processor = FrameProcessor(settings: settings, results: channel.continuation)
        (lensChanges, lensChanged) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        (statuses, status) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    func setActive(_ active: Bool, revision newRevision: Int) async {
        guard newRevision > revision else { return }
        revision = newRevision
        wantsCamera = active
        if active {
            guard device != nil || !rearDevices.isEmpty
            else {
                status.yield(.failed(CameraError.unsupported.localizedDescription))
                return
            }
            if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
                let timing = CameraPerformance.Interval("Camera authorization")
                _ = await AVCaptureDevice.requestAccess(for: .video)
                timing.end(.access)
                guard revision == newRevision else { return }
            }
            storage.withLockUnchecked { start($0) }
        } else {
            lensObservation = nil
            if let device, device.isRampingVideoZoom {
                do {
                    try device.lockForConfiguration()
                    device.cancelVideoZoomRamp()
                    device.unlockForConfiguration()
                } catch {
                    // Stopping the session still takes precedence if the device was disconnected.
                }
            }
            storage.withLock { if $0.isRunning || $0.isInterrupted { $0.stopRunning() } }
            observers.forEach { NotificationCenter.default.removeObserver($0) }
            observers.removeAll()
            status.yield(.stopped)
        }
    }

    private var resetRequested = false

    func resetOnNextStart() { resetRequested = true }

    private func start(_ session: AVCaptureSession) {
        guard wantsCamera else { return }
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
            status.yield(.denied)
            return
        }
        do {
            if device == nil { try configure(session) }
            else if resetRequested, let device, shot == nil { try resetControls(device) }
            resetRequested = false
            if observers.isEmpty { observeSession(session) }
            if let device, device.isVirtualDevice, lensObservation == nil {
                let changes = lensChanged
                let gate = settings
                lensObservation = device.observe(\.activePrimaryConstituent, options: [.new]) { _, _ in
                    // Close the frame gate immediately, before the main actor
                    // picks up the change and resets its subject history.
                    gate.withLock { $0.invalidate(viewport: $0.viewport, enabled: false) }
                    changes.yield(.constituent)
                }
            }
            if !session.isRunning {
                let timing = CameraPerformance.Interval("Start session")
                session.startRunning()
                timing.end(.start)
            }
            hardware.publish(photos.captureReadiness)
            if session.isInterrupted { status.yield(.interrupted) }
            else if session.isRunning { status.yield(.running) }
            else { status.yield(.failed("Camera couldn’t start.")) }
        } catch {
            status.yield(.failed(error.localizedDescription))
        }
    }

    private func configure(_ session: AVCaptureSession) throws {
        for camera in rearDevices where camera.isConnected {
            if camera.isVirtualDevice {
                guard camera.constituentDevices.contains(where: { $0.deviceType == .builtInWideAngleCamera }),
                      !camera.virtualDeviceSwitchOverVideoZoomFactors.isEmpty else { continue }
            }
            do {
                try install(camera, on: session)
                return
            } catch {
                // install rolls back an incompatible graph. Try a simpler device.
                if camera.deviceType == .builtInWideAngleCamera { throw error }
            }
        }
        throw CameraError.unsupported
    }

    private func install(_ camera: AVCaptureDevice, on session: AVCaptureSession) throws {
        let timing = CameraPerformance.Interval("Configure session")
        defer { timing.end(.configure) }
        let input = try AVCaptureDeviceInput(device: camera)
        session.beginConfiguration()
        defer {
            if device == nil {
                session.outputs.forEach(session.removeOutput)
                session.inputs.forEach(session.removeInput)
            }
            session.commitConfiguration()
        }
        guard session.canSetSessionPreset(.photo), session.canAddInput(input) else { throw CameraError.unsupported }
        session.sessionPreset = .photo
        session.addInput(input)
        guard session.canAddOutput(photos) else { throw CameraError.unsupported }
        session.addOutput(photos)
        guard session.canAddOutput(video) else { throw CameraError.unsupported }
        session.addOutput(video)
        let yuv = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        if video.availableVideoPixelFormatTypes.contains(yuv) {
            video.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: yuv]
        }
        video.alwaysDiscardsLateVideoFrames = true
        video.setSampleBufferDelegate(processor, queue: frameQueue)

        guard let frames = video.connection(with: .video),
              frames.isVideoRotationAngleSupported(0),
              photos.connection(with: .video) != nil else { throw CameraError.unsupported }
        frames.videoRotationAngle = 0
        if frames.isVideoMirroringSupported {
            frames.automaticallyAdjustsVideoMirroring = false
            frames.isVideoMirrored = false
        }
        if #available(iOS 26, *), photos.isCameraSensorOrientationCompensationSupported {
            photos.isCameraSensorOrientationCompensationEnabled = false
        }
        angles = SensorAngles(device: camera, photoOutput: photos)
        if let largest = camera.activeFormat.supportedMaxPhotoDimensions.max(by: {
            Int64($0.width) * Int64($0.height) < Int64($1.width) * Int64($1.height)
        }) {
            photos.maxPhotoDimensions = largest
        }
        photos.maxPhotoQualityPrioritization = .quality
        if readiness == nil {
            readiness = AVCapturePhotoOutputReadinessCoordinator(photoOutput: photos)
            readiness?.delegate = hardware
        }
        try resetControls(camera)
        device = camera
        installZoomControl(camera, session: session)
    }

    private func resetControls(_ camera: AVCaptureDevice) throws {
        try camera.lockForConfiguration()
        defer { camera.unlockForConfiguration() }
        camera.videoZoomFactor = ZoomScale(device: camera).wide
        if camera.isFocusPointOfInterestSupported { camera.focusPointOfInterest = CGPoint(x: 0.5, y: 0.5) }
        if camera.isFocusModeSupported(.continuousAutoFocus) { camera.focusMode = .continuousAutoFocus }
        if camera.isExposurePointOfInterestSupported { camera.exposurePointOfInterest = CGPoint(x: 0.5, y: 0.5) }
        if camera.isExposureModeSupported(.continuousAutoExposure) { camera.exposureMode = .continuousAutoExposure }
        if camera.minExposureTargetBias < camera.maxExposureTargetBias { camera.setExposureTargetBias(0) }
    }

    private func installZoomControl(_ camera: AVCaptureDevice, session: AVCaptureSession) {
        if #available(iOS 18, *), session.supportsControls, camera.maxAvailableVideoZoomFactor > camera.minAvailableVideoZoomFactor {
            let changes = lensChanged
            let gate = settings
            let zoom = AVCaptureSystemZoomSlider(device: camera) { _ in
                gate.withLock { $0.invalidate(viewport: $0.viewport, enabled: false) }
                changes.yield(.systemZoom)
            }
            if session.canAddControl(zoom) {
                session.setControlsDelegate(hardware, queue: .main)
                session.addControl(zoom)
            }
        }
    }

    func switchCamera() throws {
        guard wantsCamera, shot == nil, let previous = device else { throw CameraError.unsupported }
        try storage.withLockUnchecked { session in
            guard session.isRunning, !session.isInterrupted else { throw CameraError.settingChanged }
            try freezeZoom(previous, at: nil)
            lensObservation = nil
            session.beginConfiguration()
            if #available(iOS 18, *), session.supportsControls {
                session.controls.forEach(session.removeControl)
            }
            session.outputs.forEach(session.removeOutput)
            session.inputs.forEach(session.removeInput)
            device = nil
            do {
                if previous.position == .front { try configure(session) }
                else if let frontCamera { try install(frontCamera, on: session) }
                else { throw CameraError.unsupported }
            } catch {
                // Both the attempted switch and rollback finish inside one
                // outer configuration transaction. Reattach lens observation.
                try? install(previous, on: session)
                session.commitConfiguration()
                start(session)
                throw error
            }
            session.commitConfiguration()
            start(session)
        }
    }

    func controls() -> CameraControls {
        guard let device else { return CameraControls() }
        let active = device.activePrimaryConstituent ?? device
        return CameraControls(scale: ZoomScale(device: device), zoom: device.videoZoomFactor,
                              exposure: device.minExposureTargetBias...device.maxExposureTargetBias,
                              bias: device.exposureTargetBias, flashModes: photos.supportedFlashModes,
                              lens: active.localizedName, device: DeviceSnapshot(device),
                              front: device.position == .front, canSwitch: canSwitch,
                              canMirror: photos.connection(with: .video)?.isVideoMirroringSupported == true,
                              angles: angles)
    }

    struct ZoomReading: Sendable {
        let factor: Double
        let ramping: Bool
    }

    func zoomReading() -> ZoomReading? {
        guard wantsCamera, let device else { return nil }
        return ZoomReading(factor: device.videoZoomFactor, ramping: device.isRampingVideoZoom)
    }

    func zoom(_ request: ZoomRequests.Request) throws -> ZoomReading? {
        guard !Task.isCancelled, wantsCamera, let device, shot == nil,
              request.front == (device.position == .front), request.id > zoomRevision else { return nil }
        zoomRevision = request.id
        try setZoom(device, to: request.factor, ramp: request.ramp)
        return zoomReading()
    }

    private func freezeZoom(_ device: AVCaptureDevice, at factor: Double?) throws {
        if let factor {
            try setZoom(device, to: factor, ramp: false)
        } else if device.isRampingVideoZoom {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            device.cancelVideoZoomRamp()
        }
    }

    private func setZoom(_ device: AVCaptureDevice, to value: Double, ramp: Bool) throws {
        func limitedFactor() -> Double {
            min(device.maxAvailableVideoZoomFactor, max(device.minAvailableVideoZoomFactor, value))
        }
        guard device.isRampingVideoZoom || abs(device.videoZoomFactor - limitedFactor()) > 0.0001 else { return }
        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }
        let factor = limitedFactor()
        if ramp {
            device.ramp(toVideoZoomFactor: factor, withRate: 5)
        } else {
            if device.isRampingVideoZoom { device.cancelVideoZoomRamp() }
            device.videoZoomFactor = factor
        }
    }

    // Never suspend with a configuration lock held. A missing completion
    // during interruption times out and the caller refreshes from hardware.
    func configureCapture(_ adjustment: CaptureAdjustment, change: CameraChange?,
                          generation: Int, request: Int) async throws -> CameraControls {
        guard request > exposureRevision, wantsCamera, !Task.isCancelled, let device, shot == nil,
              storage.withLock({ $0.isRunning && !$0.isInterrupted }) else { throw CameraError.settingChanged }
        exposureRevision = request
        let (events, completion) = AsyncStream.makeStream(of: Bool.self, bufferingPolicy: .bufferingNewest(1))
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            let current = controls()
            guard settings.withLock({ $0.generation == generation }) else { throw CameraError.settingChanged }
            if let change {
                guard change.to == adjustment, change.allowed(on: current) else { throw CameraError.settingChanged }
            }
            switch adjustment {
            case .bias(let value):
                guard value.isFinite, current.exposure.contains(value),
                      current.exposure.lowerBound < current.exposure.upperBound else { throw CameraError.settingChanged }
                device.setExposureTargetBias(value) { _ in completion.yield(true); completion.finish() }
            case .focus(let point):
                guard change != nil, current.device.focusPoint != nil else { throw CameraError.settingChanged }
                device.focusPointOfInterest = point
                device.focusMode = .continuousAutoFocus
                completion.yield(true)
                completion.finish()
            }
        }
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            completion.finish()
        }
        defer { timeout.cancel() }
        var iterator = events.makeAsyncIterator()
        guard await iterator.next() == true, wantsCamera, request == exposureRevision, !Task.isCancelled
        else { throw CameraError.settingChanged }
        let actual = controls()
        if let change, !change.reversed.matches(actual) { throw CameraError.settingChanged }
        return actual
    }

    func focus(at point: CGPoint, generation: Int) throws {
        guard settings.withLock({ $0.generation == generation }), shot == nil else { return }
        guard storage.withLock({ $0.isRunning && !$0.isInterrupted }), let device,
              (0...1).contains(point.x), (0...1).contains(point.y) else { return }
        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }
        if device.isFocusPointOfInterestSupported, device.isFocusModeSupported(.autoFocus) {
            device.focusPointOfInterest = point
            device.focusMode = .autoFocus
        }
        if device.isExposurePointOfInterestSupported, device.isExposureModeSupported(.continuousAutoExposure) {
            device.exposurePointOfInterest = point
            device.exposureMode = .continuousAutoExposure
        }
    }

    func capture(flash: AVCaptureDevice.FlashMode, geometry: CameraGeometry, zoom: Double?,
                 accepted: Double) async throws -> CapturedFile {
        guard wantsCamera, storage.withLock({ $0.isRunning && !$0.isInterrupted }), shot == nil
        else { throw CameraError.captureFailed }
        guard photos.captureReadiness == .ready else { throw CameraError.captureFailed }
        guard geometry.apply(to: photos.connection(with: .video)) else { throw CameraError.unsupported }
        // No actor suspension between committing the last scrub and submitting this shot.
        if let device { try freezeZoom(device, at: zoom) }
        let snapshot = CameraPerformance.Interval("Pre-shot controls")
        let before = controls()
        snapshot.end(.controls)
        let settings = AVCapturePhotoSettings()
        if before.flashModes.contains(flash) { settings.flashMode = flash }
        settings.maxPhotoDimensions = photos.maxPhotoDimensions
        settings.photoQualityPrioritization = .quality
        defer { shot = nil }
        let submitted = ProcessInfo.processInfo.systemUptime
        let result: PhotoCapture.Delivery = try await withCheckedThrowingContinuation { completion in
            let delegate = PhotoCapture(completion, submitted: submitted)
            shot = delegate
            photos.capturePhoto(with: settings, delegate: delegate)
            CameraPerformance.record(.request, since: accepted, until: submitted)
        }
        CameraPerformance.record(.terminal, since: submitted)
        return CapturedFile(data: result.data, before: before, submittedAt: submitted, deliveredAt: result.time)
    }

    #if DEBUG
    func pipelineSummary() -> String {
        guard device != nil else { return "Camera capabilities unavailable" }
        func state(_ supported: Bool, _ enabled: Bool) -> String {
            supported ? (enabled ? "on" : "off") : "unsupported"
        }
        let size = photos.maxPhotoDimensions
        return [
            "Quality priority · maximum \(size.width) × \(size.height)",
            "Zero shutter lag · " + state(photos.isZeroShutterLagSupported, photos.isZeroShutterLagEnabled),
            "Responsive capture · " + state(photos.isResponsiveCaptureSupported, photos.isResponsiveCaptureEnabled),
            "Fast prioritization · " + state(photos.isFastCapturePrioritizationSupported, photos.isFastCapturePrioritizationEnabled),
            "Deferred delivery · " + state(photos.isAutoDeferredPhotoDeliverySupported, photos.isAutoDeferredPhotoDeliveryEnabled),
            "Prepared settings · \(photos.preparedPhotoSettingsArray.count)"
        ].joined(separator: "\n")
    }

    func loadTestImage(_ url: URL?) async throws -> TestImage {
        try await withCheckedThrowingContinuation { completion in
            frameQueue.async {
                completion.resume(with: Result { try TestImage(url: url) })
            }
        }
    }
    #endif

    private func observeSession(_ session: AVCaptureSession) {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            AVCaptureSession.wasInterruptedNotification,
            AVCaptureSession.interruptionEndedNotification,
            AVCaptureSession.runtimeErrorNotification
        ]
        observers = names.map { name in
            center.addObserver(forName: name, object: session, queue: nil) { [weak self] note in
                let error = note.userInfo?[AVCaptureSessionErrorKey] as? AVError
                Task { await self?.handle(name, error: error) }
            }
        }
    }

    private func handle(_ name: Notification.Name, error: AVError?) {
        guard wantsCamera else { return }
        switch name {
        case AVCaptureSession.wasInterruptedNotification where storage.withLock({ $0.isInterrupted }):
            status.yield(.interrupted)
        case AVCaptureSession.interruptionEndedNotification:
            storage.withLockUnchecked { start($0) }
        case AVCaptureSession.runtimeErrorNotification:
            if error?.code == .mediaServicesWereReset { storage.withLockUnchecked { start($0) } }
            else { status.yield(.failed(error?.localizedDescription ?? "Camera unavailable.")) }
        default: break
        }
    }
}
