import AVFoundation

// UI multipliers are relative to the wide camera. AVFoundation uses the
// widest constituent as the hardware origin on virtual rear cameras.
struct ZoomScale: Equatable, Sendable {
    let bounds: ClosedRange<Double>
    let multiplier: Double
    let presets: [Double] // hardware factors, including secondary native crops
    let lensFactors: [Double] // constituent positions only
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
        lensFactors = Set(lenses.filter { bounds.contains($0) }).sorted()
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

    func hardware(forDisplayed value: Double) -> Double { clamped(value / multiplier) }

    var adjustable: Bool { bounds.lowerBound < bounds.upperBound }
}

struct CameraControls: Sendable {
    var scale = ZoomScale(bounds: 1...1)
    var zoom = 1.0
    var exposure: ClosedRange<Float> = 0...0
    var bias: Float = 0
    var flashModes: [AVCaptureDevice.FlashMode] = [.off]
    var lens = ""
    var device = DeviceSnapshot()
    var front = false
    var canSwitch = false
    var canMirror = false
    var angles = SensorAngles()

    var canMeterOrFocus: Bool {
        device.metering || (device.focusPointSupported && device.singleFocusSupported)
    }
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

// Read on the camera executor. The control surface is the virtual device,
// while identity and minimum focus distance describe its active constituent.
struct DeviceSnapshot: Sendable {
    var id = ""
    var iso: Float = 0
    var seconds = 0.0
    var isoRange: ClosedRange<Float>?
    var durationRange: ClosedRange<Double>?
    var customExposure = false
    var continuousExposureSupported = false
    var focusPointSupported = false
    var singleFocusSupported = false
    var continuousFocusSupported = false
    var automaticWhiteBalanceSupported = false
    var exposureLock = false
    var autoExposure = false
    var metering = false
    var focusPoint: CGPoint?
    var focusLock = false
    var manualLens = false
    var lensPosition: Float = 0
    var minimumFocusMM: Int?
    var autoWhiteBalance = false
    var whiteBalanceLock = false
    var customGains = false
    var maxGain: Float = 0
    var gains = SIMD3<Float>.zero
    var kelvin: Float?
    var adjusting = false
    var dimensions: [CGSize] = []

    init() {}

    init(_ device: AVCaptureDevice) {
        let active = device.activePrimaryConstituent ?? device
        id = active.uniqueID
        let format = device.activeFormat
        iso = device.iso
        seconds = device.exposureDuration.seconds
        if format.minISO > 0, format.maxISO >= format.minISO { isoRange = format.minISO...format.maxISO }
        let minTime = format.minExposureDuration.seconds, maxTime = format.maxExposureDuration.seconds
        if minTime > 0, maxTime.isFinite, minTime <= maxTime { durationRange = minTime...maxTime }
        customExposure = device.isExposureModeSupported(.custom)
        exposureLock = device.isExposureModeSupported(.locked)
        autoExposure = device.exposureMode == .continuousAutoExposure
        continuousExposureSupported = device.isExposureModeSupported(.continuousAutoExposure)
        metering = device.isExposurePointOfInterestSupported && continuousExposureSupported
        focusPointSupported = device.isFocusPointOfInterestSupported
        singleFocusSupported = device.isFocusModeSupported(.autoFocus)
        continuousFocusSupported = device.isFocusModeSupported(.continuousAutoFocus)
        automaticWhiteBalanceSupported = device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance)
        if focusPointSupported, continuousFocusSupported,
           device.focusMode == .continuousAutoFocus { focusPoint = device.focusPointOfInterest }
        focusLock = device.isFocusModeSupported(.locked)
        manualLens = device.isLockingFocusWithCustomLensPositionSupported
        lensPosition = device.lensPosition
        minimumFocusMM = active.minimumFocusDistance > 0 ? active.minimumFocusDistance : nil
        autoWhiteBalance = device.whiteBalanceMode == .continuousAutoWhiteBalance
        whiteBalanceLock = device.isWhiteBalanceModeSupported(.locked)
        customGains = device.isLockingWhiteBalanceWithCustomDeviceGainsSupported
        maxGain = device.maxWhiteBalanceGain
        let wb = device.deviceWhiteBalanceGains
        gains = SIMD3(wb.redGain, wb.greenGain, wb.blueGain)
        if [wb.redGain, wb.greenGain, wb.blueGain].allSatisfy({ $0.isFinite && $0 >= 1 && $0 <= maxGain }) {
            let temperature = device.temperatureAndTintValues(for: wb).temperature
            if temperature.isFinite && temperature > 0 { kelvin = temperature }
        }
        adjusting = device.isAdjustingExposure || device.isAdjustingFocus
        dimensions = format.supportedMaxPhotoDimensions.map { CGSize(width: Int($0.width), height: Int($0.height)) }
    }
}

extension CameraControls {
    func canReach(_ target: FramingTarget) -> Bool {
        let optics = GuideOptics(zoom: target.initialZoom, bounds: scale.bounds, presets: scale.presets)
        return optics.supports(max(target.item.rect.width, target.item.rect.height))
    }

    func captureHardware(visibleFocus: CGPoint?, flash: AVCaptureDevice.FlashMode) -> CaptureHardware {
        CaptureHardware(lensID: device.id, bias: bias, bounds: exposure, autoExposure: device.autoExposure,
                        continuousFocusPoint: device.focusPoint == nil ? nil : visibleFocus, adjusting: device.adjusting,
                        iso: device.iso, seconds: device.seconds, flashPossible: flash != .off)
    }
}

// Both coordinates in a focus change are in AVFoundation device space.
struct CameraChange: Sendable, Equatable {
    let lensID: String
    let from: CaptureAdjustment
    let to: CaptureAdjustment

    var reversed: Self { Self(lensID: lensID, from: to, to: from) }

    func matches(_ controls: CameraControls) -> Bool {
        guard controls.device.id == lensID else { return false }
        switch from {
        case .bias(let value): return abs(controls.bias - value) < 0.025
        case .focus(let p):
            guard let point = controls.device.focusPoint else { return false }
            return hypot(point.x - p.x, point.y - p.y) < 0.01
        }
    }

    func allowed(on controls: CameraControls) -> Bool {
        guard matches(controls) else { return false }
        switch (from, to) {
        case (.bias, .bias(let value)):
            return controls.device.autoExposure && value.isFinite && controls.exposure.contains(value)
                && controls.exposure.lowerBound < controls.exposure.upperBound
        case (.focus, .focus(let point)): return (0...1).contains(point.x) && (0...1).contains(point.y)
        default: return false
        }
    }
}
