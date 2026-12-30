import Vision

// Queue-confined. Reuse the detector requests, but create a new image
// handler for each input. Never consume results from a failed request.
final class VisionAnalyzer {
    private let faces = VNDetectFaceRectanglesRequest()
    private let saliency = VNGenerateObjectnessBasedSaliencyImageRequest()
    private let horizon = VNDetectHorizonRequest()

    func analyze(_ pixels: CVPixelBuffer, viewport: CGSize,
                 geometry: CameraGeometry = CameraGeometry(), isCurrent: () -> Bool = { true }) throws -> SceneObservation {
        let upright = geometry.upright(CGSize(width: CVPixelBufferGetWidth(pixels), height: CVPixelBufferGetHeight(pixels)))
        let handler = VNImageRequestHandler(cvPixelBuffer: pixels, orientation: geometry.exif)
        return try perform(handler, upright: upright, viewport: viewport, isCurrent: isCurrent)
    }

    func analyze(_ image: CGImage) throws -> SceneObservation {
        let size = CGSize(width: image.width, height: image.height)
        return try perform(VNImageRequestHandler(cgImage: image, orientation: .up), upright: size, viewport: size)
    }

    private func perform(_ handler: VNImageRequestHandler, upright: CGSize, viewport: CGSize,
                         isCurrent: () -> Bool = { true }) throws -> SceneObservation {
        horizon.regionOfInterest = CoordinateConverter(upright: upright, viewport: viewport)?.visible ?? .frame
        let start = ProcessInfo.processInfo.systemUptime
        var failures: [String] = []
        // A device can support only some requests. Preserve useful partial results.
        var lastError: Error?
        func run(_ request: VNRequest, _ name: String) {
            #if targetEnvironment(simulator)
            // Simulator GPU inference can fail even when the request is available.
            if let stages = try? request.supportedComputeStageDevices {
                for (stage, devices) in stages {
                    for case let .cpu(cpu) in devices {
                        request.setComputeDevice(.cpu(cpu), for: stage)
                    }
                }
            }
            #endif
            do { try handler.perform([request]) }
            catch {
                #if DEBUG
                print("Vision request \(name) failed: \(error.localizedDescription)")
                #endif
                failures.append(name)
                lastError = error
            }
        }
        guard isCurrent() else { throw CancellationError() }
        run(saliency, "objectness")
        guard isCurrent() else { throw CancellationError() }
        run(faces, "faces")
        guard isCurrent() else { throw CancellationError() }
        run(horizon, "horizon")
        if failures.count == 3, let lastError { throw lastError }
        let boxes = (failures.contains("objectness") ? [] : saliency.results ?? []).flatMap { $0.salientObjects ?? [] }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        let people = (failures.contains("faces") ? [] : faces.results ?? []).map {
            SubjectObservation(kind: .face, confidence: Double($0.confidence), visionBox: $0.boundingBox)
        }
        let regions = boxes.map {
            SubjectObservation(kind: .salient, confidence: Double($0.confidence), visionBox: $0.boundingBox)
        }
        let tilt = failures.contains("horizon") ? nil : horizon.results?.first.flatMap { Horizon(radians: $0.angle, confidence: Double($0.confidence)) }
        return SceneObservation(imageSize: upright, subjects: people + regions, horizon: tilt,
                                latencyMS: elapsed * 1000, failures: failures)
    }
}

#if DEBUG
struct TestImage: Sendable {
    let image: CGImage
    let observation: SceneObservation

    init(url: URL?) throws {
        guard let url else {
            let chart = try TestScene.draw()
            image = chart
            observation = try VisionAnalyzer().analyze(chart)
            return
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1600,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { throw CocoaError(.fileReadCorruptFile) }
        image = cgImage
        observation = try VisionAnalyzer().analyze(cgImage)
    }
}
#endif
