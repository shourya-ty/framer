import AVFoundation
import os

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
    var enabled = false
    var generation = 0

    mutating func invalidate(viewport: CGSize, enabled: Bool) {
        generation += 1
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
}

// The delegate's mutable state belongs exclusively to the serial output
// queue. No pixel buffer or request crosses a queue boundary.
final class FrameProcessor: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let settings: OSAllocatedUnfairLock<AnalysisSettings>
    private let results: AsyncStream<AnalysisResult>.Continuation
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
            let signature = SceneSignature(pixels)
            let scene = try? VisionAnalyzer().analyze(pixels, viewport: config.viewport)
            let now = ProcessInfo.processInfo.systemUptime
            if config.generation != generation {
                completions.removeAll()
                generation = config.generation
            }
            if scene != nil { completions.append(now) }
            completions = Array(completions.suffix(9))
            let duration = now - (completions.first ?? now)
            let rate = duration > 0 && completions.count > 1 ? Double(completions.count - 1) / duration : nil
            results.yield(AnalysisResult(generation: generation, observation: scene, frequency: rate, completed: now, signature: signature))
        }
    }
}

// A coarse luma fingerprint catches cuts even if a new region occupies the
// same location. Read only the Y plane of supported buffers, without a copy.
struct SceneSignature: Sendable {
    let samples: [Double]

    init(samples: [Double]) { self.samples = samples }

    init?(_ buffer: CVPixelBuffer) {
        guard [kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
            .contains(CVPixelBufferGetPixelFormatType(buffer)),
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let bytes = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let width = CVPixelBufferGetWidthOfPlane(buffer, 0)
        let height = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        var cells: [Double] = []
        for row in 0..<8 {
            let y = (2 * row + 1) * height / 16
            for col in 0..<8 {
                let x = (2 * col + 1) * width / 16
                cells.append(Double(bytes[y * stride + x]))
            }
        }
        samples = cells
    }

    func differs(from previous: SceneSignature) -> Bool {
        guard samples.count == previous.samples.count, !samples.isEmpty else { return true }
        let delta = zip(samples, previous.samples).map(-)
        let shift = delta.reduce(0, +) / Double(delta.count)
        let structure = delta.reduce(0) { $0 + abs($1 - shift) } / Double(delta.count)
        return structure > 46 || abs(shift) > 85
    }
}
