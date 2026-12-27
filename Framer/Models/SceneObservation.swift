import Foundation

struct SubjectObservation: Sendable {
    enum Kind: String { case face, salient }
    let kind: Kind
    let confidence: Double
    let visionBox: CGRect
}

struct Horizon: Sendable, Equatable {
    // A positive image correction (CCW in Vision) requires rolling the phone clockwise.
    let clockwiseDegrees: Double
    let confidence: Double

    init?(radians: Double, confidence: Double) {
        let degrees = radians * 180 / .pi
        guard confidence >= 0.65, confidence <= 1, degrees.isFinite, abs(degrees) <= 30 else { return nil }
        clockwiseDegrees = degrees
        self.confidence = confidence
    }
}

struct SceneObservation: Sendable {
    let imageSize: CGSize // upright pixels
    let subjects: [SubjectObservation]
    let horizon: Horizon?
    let latencyMS: Double
    let failures: [String]
}

struct Placement: Equatable {
    let kind: SubjectObservation.Kind
    let box: CGRect // clipped, normalized preview coordinates, top left origin
    var center: CGPoint { CGPoint(x: box.midX, y: box.midY) }
    let confidence: Double
    let nearestThird: CGPoint
    let distance: Double
    let alignment: Double
    let centered: Bool
    let margin: Double
    let nearBoundary: Bool
}

struct Composition {
    let subjects: [Placement]
    var primary: Placement? { subjects.first }
    let horizon: Horizon?
}
