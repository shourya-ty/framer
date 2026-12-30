import Foundation

enum CaptureBehavior: String, Codable, CaseIterable, Sendable {
    case review = "Review", quick = "Quick Capture", saveAndReview = "Save and Review"
    var automatic: Bool { self != .review }
    var opensReview: Bool { self != .quick }
}

struct CameraPreferences: Codable, Equatable {
    var startingMode = CameraMode.coach
    var behavior = CaptureBehavior.review
    var aspect = PhotoAspect.standard
    var grid = false
    var level = false
    var haptics = true
    var mirror = true
    var captureSuggestions = true

    private static let key = "camera.preferences.v1"

    static func read(from defaults: UserDefaults) -> Self {
        guard let bytes = defaults.data(forKey: key),
              let value = try? JSONDecoder().decode(Self.self, from: bytes) else { return Self() }
        return value
    }

    func write(to defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }

    static func reset(in defaults: UserDefaults) -> Self {
        defaults.removeObject(forKey: key)
        return Self()
    }
}

// Applies to the visible file only. Automatic writes can outlive Review.
// A successful add-only transaction is the only transition to saved.
enum OriginalState: Equatable {
    case unsaved, saving, failed, saved, existing

    var protected: Bool { self == .existing || self == .saved }
    var canSave: Bool { self == .unsaved || self == .failed }

    mutating func begin() -> Bool {
        guard canSave else { return false }
        self = .saving
        return true
    }

    mutating func complete(success: Bool) {
        guard self == .saving else { return }
        self = success ? .saved : .failed
    }
}
