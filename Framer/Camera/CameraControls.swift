import AVFoundation

// UI multipliers are relative to the wide camera. AVFoundation uses the
// widest constituent as the hardware origin on virtual rear cameras.
struct ZoomScale: Equatable, Sendable {
    let bounds: ClosedRange<Double>
    let multiplier: Double
    let presets: [Double] // hardware factors
    let wide: Double

    init(bounds: ClosedRange<Double>, switchFactors: [Double] = [], wideIndex: Int? = nil,
         displayMultiplier: Double? = nil, nativeCrops: [Double] = []) {
        self.bounds = bounds
        let lenses = [1.0] + switchFactors
        let index = wideIndex ?? 0
        let reference = lenses.indices.contains(index) ? lenses[index] : 1
        let factor = displayMultiplier.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            ?? (reference > 0 && reference.isFinite ? 1 / reference : 1)
        multiplier = factor
        let initial = min(bounds.upperBound, max(bounds.lowerBound, 1 / factor))
        wide = initial
        let available = (lenses + nativeCrops + [initial]).filter { bounds.contains($0) }
        presets = available.sorted().reduce(into: []) { values, next in
            if let last = values.last, (next - last) * factor < 0.05 { return }
            values.append(next)
        }
    }

    func clamped(_ hardware: Double) -> Double {
        guard hardware.isFinite else { return wide }
        return min(bounds.upperBound, max(bounds.lowerBound, hardware))
    }

    func displayed(_ hardware: Double) -> Double { clamped(hardware) * multiplier }
}

struct CameraControls: Sendable {
    var scale = ZoomScale(bounds: 1...1)
    var zoom = 1.0
    var exposure: ClosedRange<Float> = 0...0
    var bias: Float = 0
    var flashModes: [AVCaptureDevice.FlashMode] = [.off]
    var lens = ""
}

extension ZoomScale {
    init(device: AVCaptureDevice) {
        let multiplier: Double?
        if #available(iOS 18, *) { multiplier = device.displayVideoZoomFactorMultiplier }
        else { multiplier = nil }
        self.init(bounds: device.minAvailableVideoZoomFactor...device.maxAvailableVideoZoomFactor,
                  switchFactors: device.virtualDeviceSwitchOverVideoZoomFactors.map(\.doubleValue),
                  wideIndex: device.constituentDevices.firstIndex { $0.deviceType == .builtInWideAngleCamera },
                  displayMultiplier: multiplier, nativeCrops: device.activeFormat.secondaryNativeResolutionZoomFactors.map { Double($0) })
    }
}
