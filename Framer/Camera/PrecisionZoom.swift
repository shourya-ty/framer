import Foundation

// Zoom lives in hardware units. Tick spacing and spoken steps live in display units.
struct ZoomDial {
    let scale: ZoomScale
    static let octave: Double = 132

    func factor(from start: Double, drag: Double) -> Double {
        guard drag.isFinite else { return scale.clamped(start) }
        let position = log2(scale.clamped(start)) - drag / Self.octave
        if position <= log2(scale.bounds.lowerBound) { return scale.bounds.lowerBound }
        if position >= log2(scale.bounds.upperBound) { return scale.bounds.upperBound }
        return exp2(position)
    }

    func offset(of factor: Double, from current: Double) -> Double {
        Self.octave * log2(scale.clamped(factor) / scale.clamped(current))
    }

    static func stop(at fraction: Double, among stops: [Double]) -> Double? {
        guard fraction.isFinite, !stops.isEmpty else { return nil }
        let index = Int(min(1, max(0, fraction)) * Double(stops.count))
        return stops[min(index, stops.count - 1)]
    }

    func step(from current: Double, increasing: Bool) -> Double {
        let value = scale.displayed(current)
        let next = increasing ? floor(value * 10 + 1e-8) + 1 : ceil(value * 10 - 1e-8) - 1
        return scale.hardware(forDisplayed: next / 10)
    }

    // Advance the anchor even at an end stop, so reversing never has a dead zone.
    struct Scrub {
        private(set) var value: Double
        private(set) var translation = 0.0
        private var lastLens: Double?

        init(start: Double) { value = start }

        mutating func move(to distance: Double, dial: ZoomDial) -> Bool {
            let previous = value
            value = dial.factor(from: value, drag: distance - translation)
            translation = distance
            if let lastLens, abs(dial.offset(of: lastLens, from: previous)) > 10 {
                self.lastLens = nil
            }
            let crossed = dial.scale.lensFactors.first {
                $0 != lastLens && ((previous < $0 && value >= $0) || (previous > $0 && value <= $0))
            }
            if let crossed { lastLens = crossed }
            return crossed != nil
        }
    }
}

// Main actor owns one in-flight operation and one replaceable next value. A
// revision survives cancellation so a late completion cannot win after a flip.
struct ZoomRequests {
    struct Request: Equatable, Sendable {
        let id: Int
        let factor: Double
        let ramp: Bool
        let front: Bool
    }

    private(set) var revision = 0
    private(set) var pending: Request?
    private(set) var inFlight: Request?

    mutating func submit(_ factor: Double, ramp: Bool, front: Bool) {
        revision += 1
        pending = Request(id: revision, factor: factor, ramp: ramp, front: front)
    }

    mutating func take() -> Request? {
        guard inFlight == nil, let pending else { return nil }
        self.pending = nil
        inFlight = pending
        return pending
    }

    mutating func finish(_ request: Request) -> Bool {
        guard inFlight == request else { return false }
        inFlight = nil
        return request.id == revision
    }

    // A scrub already shows the requested value. A preset ramp shows actual
    // progress, so the shutter should stop it where the camera has reached.
    var captureFactor: Double? {
        guard let request = pending ?? inFlight, !request.ramp else { return nil }
        return request.factor
    }

    mutating func invalidate() {
        revision += 1
        pending = nil
        inFlight = nil
    }
}
