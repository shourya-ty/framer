import AVFoundation
import os
import CoreImage

struct FrameSampler {
    private let interval: Double
    private var lastTime: Double?

    init(framesPerSecond: Double = 4) {
        precondition(framesPerSecond.isFinite && framesPerSecond > 0)
        interval = 1 / framesPerSecond
    }

    mutating func accepts(_ time: Double) -> Bool {
        guard time.isFinite else { return false }
        if let lastTime, time >= lastTime, time - lastTime < interval { return false }
        lastTime = time
        return true
    }
}

struct AnalysisSettings: Sendable, Equatable {
    var viewport = CGSize.zero
    var geometry = CameraGeometry()
    var enabled = false
    var generation = 0
    var nextAssessment = 0.0

    mutating func invalidate(viewport: CGSize, enabled: Bool, geometry: CameraGeometry? = nil) {
        if let geometry { self.geometry = geometry }
        generation += 1
        nextAssessment = 0
        self.viewport = viewport
        self.enabled = enabled && viewport.width > 0 && viewport.height > 0
    }

    func accepts(_ result: AnalysisResult, now: Double) -> Bool {
        enabled && result.generation == generation && now - result.completed < 1
    }
}

struct AnalysisResult: Sendable {
    let generation: Int
    let observation: SceneObservation?
    let frequency: Double?
    let completed: Double
    var signature: SceneSignature? = nil
    var snapshot: CGImage? = nil
}

// The delegate's mutable state belongs exclusively to the serial output
// queue. No pixel buffer or request crosses a queue boundary.
final class FrameProcessor: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let settings: OSAllocatedUnfairLock<AnalysisSettings>
    private let results: AsyncStream<AnalysisResult>.Continuation
    private lazy var renderer = CIContext(options: [.cacheIntermediates: false])
    private var lastSnapshot = -Double.infinity
    private var sampler: FrameSampler
    private var generation = -1
    private var completions: [Double] = []

    init(settings: OSAllocatedUnfairLock<AnalysisSettings>,
         results: AsyncStream<AnalysisResult>.Continuation, framesPerSecond: Double = 4) {
        self.settings = settings
        self.results = results
        sampler = FrameSampler(framesPerSecond: framesPerSecond)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        let config = settings.withLock { $0 }
        guard config.enabled, sampler.accepts(CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds),
              let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        autoreleasepool {
            let sensor = CGSize(width: CVPixelBufferGetWidth(pixels), height: CVPixelBufferGetHeight(pixels))
            let upright = config.geometry.upright(sensor)
            guard let converter = CoordinateConverter(upright: upright, viewport: config.viewport) else { return }
            let visible = converter.visible
            // Centered crops are mirror-invariant. Swap their axes for a
            // quarter-turn so movement outside the chosen frame is ignored.
            let sensorCrop = config.geometry.degrees % 180 == 0 ? visible :
                CGRect(x: visible.minY, y: visible.minX, width: visible.height, height: visible.width)
            let signature = SceneSignature(pixels, crop: sensorCrop)
            let scene = try? VisionAnalyzer().analyze(pixels, viewport: config.viewport, geometry: config.geometry)
            let now = ProcessInfo.processInfo.systemUptime
            if config.generation != generation {
                completions.removeAll()
                lastSnapshot = -.infinity
                generation = config.generation
            }
            if scene != nil { completions.append(now) }
            completions = Array(completions.suffix(9))
            let duration = now - (completions.first ?? now)
            let rate = duration > 0 && completions.count > 1 ? Double(completions.count - 1) / duration : nil
            var snapshot: CGImage?
            if now >= config.nextAssessment, now - lastSnapshot >= 0.35, let scene {
                lastSnapshot = now
                // Render eagerly before returning the camera buffer. Core Image
                // and the converter's visible rect both use bottom-left origins.
                let upright = CIImage(cvPixelBuffer: pixels).oriented(config.geometry.exif)
                let crop = converter.visible.pixels(in: scene.imageSize)
                let factor = min(1, 640 / max(crop.width, crop.height))
                let scaled = upright.cropped(to: crop).transformed(by: CGAffineTransform(
                    translationX: -crop.minX, y: -crop.minY)).transformed(by: CGAffineTransform(scaleX: factor, y: factor))
                let output = CGRect(x: 0, y: 0, width: (crop.width * factor).rounded(), height: (crop.height * factor).rounded())
                snapshot = renderer.createCGImage(scaled, from: output, format: .RGBA8,
                                                  colorSpace: CGColorSpaceCreateDeviceRGB(), deferred: false)
            }
            results.yield(AnalysisResult(generation: generation, observation: scene, frequency: rate,
                                         completed: now, signature: signature, snapshot: snapshot))
        }
    }
}

// A coarse luma fingerprint catches cuts even if a new region occupies the
// same location. Read only the Y plane of supported buffers, without a copy.
struct SceneSignature: Sendable {
    let samples: [Double]

    init(samples: [Double]) { self.samples = samples }

    init?(_ buffer: CVPixelBuffer, crop: CGRect = .frame) {
        guard CGRect.frame.contains(crop), !crop.isEmpty else { return nil }
        guard [kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
            .contains(CVPixelBufferGetPixelFormatType(buffer)),
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let bytes = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let width = CVPixelBufferGetWidthOfPlane(buffer, 0)
        let height = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let rect = crop.pixels(in: CGSize(width: width, height: height))
        var cells: [Double] = []
        for row in 0..<8 {
            let y = min(height - 1, Int(rect.minY + CGFloat(2 * row + 1) * rect.height / 16))
            for col in 0..<8 {
                let x = min(width - 1, Int(rect.minX + CGFloat(2 * col + 1) * rect.width / 16))
                cells.append(Double(bytes[y * stride + x]))
            }
        }
        samples = cells
    }

    func differs(from previous: SceneSignature, motion: Bool = false) -> Bool {
        guard samples.count == previous.samples.count, !samples.isEmpty else { return true }
        let delta = zip(samples, previous.samples).map(-)
        let shift = delta.reduce(0, +) / Double(delta.count)
        let structure = delta.reduce(0) { $0 + abs($1 - shift) } / Double(delta.count)
        return structure > (motion ? 23 : 46) || abs(shift) > (motion ? 44 : 85)
    }
}
