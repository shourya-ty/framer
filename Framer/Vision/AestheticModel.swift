import Vision

enum AestheticModel {
    static func score(_ image: CGImage) -> AestheticSignal? {
        guard #available(iOS 18, macOS 15, *) else { return nil }
        #if targetEnvironment(simulator)
        // CPU-only simulator inference returned the same strongly negative
        // value on unrelated fixtures. Keep opt-in diagnostics available.
        guard ProcessInfo.processInfo.arguments.contains("-FramerSimulatorAesthetics") else { return nil }
        #endif
        let request = VNCalculateImageAestheticsScoresRequest()
        do {
            let stages = try request.supportedComputeStageDevices
            guard !stages.isEmpty, stages.values.allSatisfy({ !$0.isEmpty }) else { return nil }
            #if targetEnvironment(simulator)
            for (stage, devices) in stages {
                for case let .cpu(cpu) in devices { request.setComputeDevice(.cpu(cpu), for: stage) }
            }
            #endif
            try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
            guard let result = request.results?.first, result.overallScore.isFinite else { return nil }
            return AestheticSignal(overall: Double(result.overallScore), utility: result.isUtility)
        } catch { return nil }
    }
}
