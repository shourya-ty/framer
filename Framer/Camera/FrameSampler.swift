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
}

struct AnalysisResult: Sendable {
    let generation: Int
    let observation: SceneObservation?
    let frequency: Double?
    let completed: Double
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
            results.yield(AnalysisResult(generation: generation, observation: scene, frequency: rate, completed: now))
        }
    }
}
