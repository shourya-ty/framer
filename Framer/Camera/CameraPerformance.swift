import Foundation
import os
import UIKit

// A signpost interval has its own ID, including when two saves overlap the
// shutter. Only durations enter the Debug history. No shot identifiers or data.
enum CameraPerformance {
    enum Metric: String, CaseIterable, Sendable {
        case interface = "App entry → UI"
        case initialize = "Camera initialization"
        case discovery = "Rear camera discovery"
        case access = "Camera permission prompt"
        case configure = "Session configuration"
        case start = "Session startRunning"
        case viewfinder = "App entry → first preview"
        case usable = "App entry → first shutter"
        case feedback = "Accepted → feedback"
        case request = "Accepted → request"
        case controls = "Pre-shot controls"
        case delivery = "Request → photo callback"
        case processing = "Full file representation"
        case terminal = "Request → completed file"
        case initial = "First review decode"
        case visible = "Photo callback → review"
        case review = "Accepted → review"
        case upgrade = "Editing source decode"
        case styles = "Creative styles"
        case advice = "Review recommendations"
        case tile = "Style thumbnail"
        case export = "Full resolution export"
        case transaction = "Photos transaction"
        case save = "Save incl. access and thumbnail"
        case next = "Accepted → next shutter incl. review"
        case quickNext = "Quick → next shutter"
        case restore = "Leave review → shutter"
        case stop = "Deactivate → session stopped"
        case resume = "Foreground → preview"
        case resumeReady = "Foreground → shutter"
        case frame = "Sampled frame"
        case assessment = "Live assessment"
    }

    static var now: Double { ProcessInfo.processInfo.systemUptime }
    private static let signposter = OSSignposter(subsystem: "Framer", category: .pointsOfInterest)

    struct Interval: Sendable {
        private let name: StaticString
        private let state: OSSignpostIntervalState
        let start: Double

        init(_ name: StaticString) {
            start = now
            self.name = name
            state = signposter.beginInterval(name, id: signposter.makeSignpostID())
        }

        func end(_ metric: Metric? = nil) {
            signposter.endInterval(name, state)
            if let metric { record(metric, since: start) }
        }
    }

    static func record(_ metric: Metric, since start: Double, until end: Double = now) {
        let ms = (end - start) * 1000
        guard start > 0, ms >= 0, ms.isFinite else { return }
        signposter.emitEvent("Camera timing", "\(metric.rawValue, privacy: .public) \(ms) ms")
        #if DEBUG
        history.withLock { $0[metric, default: Samples()].add(ms) }
        #endif
    }

    @MainActor private(set) static var launch: Double?
    @MainActor static func beginLaunch() {
        launch = now
        signposter.emitEvent("App entry")
    }

    #if DEBUG
    struct Samples: Sendable {
        private(set) var values: [Double] = []

        mutating func add(_ ms: Double) {
            if values.count == 60 { values.removeFirst() }
            values.append(ms)
        }

        var summary: String {
            guard let last = values.last else { return "—" }
            let sorted = values.sorted()
            let n = sorted.count
            let median = (sorted[(n - 1) / 2] + sorted[n / 2]) / 2
            let p95 = sorted[Int(ceil(Double(n) * 0.95)) - 1]
            let recent = values.suffix(3).reversed().map { String(format: "%.1f", $0) }.joined(separator: " · ")
            guard n > 1 else { return String(format: "%.1f ms", last) }
            return recent + " ms\n" + String(format: "Median %.1f   p95 %.1f   n %d", median, p95, n)
        }
    }

    private static let history = OSAllocatedUnfairLock(initialState: [Metric: Samples]())
    static func snapshot() -> [Metric: Samples] { history.withLock { $0 } }
    static func clear() { history.withLock { $0.removeAll() } }
    #endif
}

// A single display tick after SwiftUI installs a view is a presentation
// proxy. It cannot measure scan-out or the sensor's actual exposure time.
@MainActor
final class DisplayCheckpoint {
    private let action: () -> Void

    private init(_ action: @escaping () -> Void) { self.action = action }

    static func next(_ action: @escaping () -> Void) {
        let link = CADisplayLink(target: DisplayCheckpoint(action), selector: #selector(fire(_:)))
        link.add(to: .main, forMode: .common)
    }

    @objc private func fire(_ link: CADisplayLink) {
        link.invalidate()
        action()
    }
}
