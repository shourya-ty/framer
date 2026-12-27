import AVFoundation
import os

enum CameraError: LocalizedError {
    case unsupported, captureFailed, libraryDenied

    var errorDescription: String? {
        switch self {
        case .unsupported: "A compatible rear camera is unavailable."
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
    private let storage = OSAllocatedUnfairLock(uncheckedState: AVCaptureSession())
    private let photos = AVCapturePhotoOutput()
    private let video = AVCaptureVideoDataOutput()
    private let frameQueue = DispatchQueue(label: "Framer.frames", qos: .userInitiated)
    private let processor: FrameProcessor
    nonisolated let analysis: AsyncStream<AnalysisResult>
    nonisolated let settings = OSAllocatedUnfairLock(initialState: AnalysisSettings())
    private var device: AVCaptureDevice?
    private var shot: PhotoCapture?
    private var wantsCamera = false
    private var revision = 0
    private var observers: [NSObjectProtocol] = []
    nonisolated let statuses: AsyncStream<CameraStatus>
    private let status: AsyncStream<CameraStatus>.Continuation

    @MainActor func bindPreview(_ layer: AVCaptureVideoPreviewLayer) {
        storage.withLockUnchecked { layer.session = $0 }
    }

    init() {
        let channel = AsyncStream.makeStream(of: AnalysisResult.self, bufferingPolicy: .bufferingNewest(1))
        analysis = channel.stream
        processor = FrameProcessor(settings: settings, results: channel.continuation)
        (statuses, status) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    func setActive(_ active: Bool, revision newRevision: Int) async {
        guard newRevision > revision else { return }
        revision = newRevision
        wantsCamera = active
        if active {
            guard device != nil || AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) != nil
            else {
                status.yield(.failed(CameraError.unsupported.localizedDescription))
                return
            }
            if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .video)
                guard revision == newRevision else { return }
            }
            storage.withLockUnchecked { start($0) }
        } else {
            storage.withLock { $0.stopRunning() }
            observers.forEach { NotificationCenter.default.removeObserver($0) }
            observers.removeAll()
            status.yield(.stopped)
        }
    }

    private func start(_ session: AVCaptureSession) {
        guard wantsCamera else { return }
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
            status.yield(.denied)
            return
        }
        do {
            if device == nil { try configure(session) }
            if observers.isEmpty { observeSession(session) }
            if !session.isRunning { session.startRunning() }
            if session.isInterrupted { status.yield(.interrupted) }
            else if session.isRunning { status.yield(.running) }
            else { status.yield(.failed("Camera couldn’t start.")) }
        } catch {
            status.yield(.failed(error.localizedDescription))
        }
    }

    private func configure(_ session: AVCaptureSession) throws {
        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
        else { throw CameraError.unsupported }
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
        video.alwaysDiscardsLateVideoFrames = true
        video.setSampleBufferDelegate(processor, queue: frameQueue)

        // Upright rear camera. Keep the video data in sensor orientation.
        guard let still = photos.connection(with: .video), still.isVideoRotationAngleSupported(90),
              let frames = video.connection(with: .video), frames.isVideoRotationAngleSupported(0)
        else { throw CameraError.unsupported }
        still.videoRotationAngle = 90
        frames.videoRotationAngle = 0
        if let largest = camera.activeFormat.supportedMaxPhotoDimensions.max(by: {
            Int64($0.width) * Int64($0.height) < Int64($1.width) * Int64($1.height)
        }) {
            photos.maxPhotoDimensions = largest
        }
        photos.maxPhotoQualityPrioritization = .quality
        device = camera
    }

    func focus(at point: CGPoint) throws {
        guard storage.withLock({ $0.isRunning }), let device else { return }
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

    func capture() async throws -> ReviewPhoto {
        guard wantsCamera, storage.withLock({ $0.isRunning && !$0.isInterrupted }), shot == nil
        else { throw CameraError.captureFailed }
        let settings = AVCapturePhotoSettings()
        settings.maxPhotoDimensions = photos.maxPhotoDimensions
        settings.photoQualityPrioritization = .quality
        defer { shot = nil }
        let data: Data = try await withCheckedThrowingContinuation { completion in
            let delegate = PhotoCapture(completion)
            shot = delegate
            photos.capturePhoto(with: settings, delegate: delegate)
        }
        return try ReviewPhoto(data: data)
    }

    #if DEBUG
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
