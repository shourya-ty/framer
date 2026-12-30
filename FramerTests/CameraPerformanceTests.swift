#if DEBUG
import XCTest
import ImageIO
import CoreVideo
import UniformTypeIdentifiers
@testable import Framer

// Control the actual suspension point instead of assuming Photos takes a
// particular amount of time. Each permit resolves exactly one transaction.
private actor ControlledLibrary: PhotoWriting {
    private(set) var calls: [CapturedFile] = []
    private var waiting: [CheckedContinuation<Bool, Never>] = []

    func save(_ file: CapturedFile, choice: SaveChoice) async throws -> RecentPhoto {
        calls.append(file)
        let saved = await withCheckedContinuation { waiting.append($0) }
        guard saved else { throw CameraError.libraryDenied }
        return RecentPhoto(file: file, thumbnail: nil)
    }

    func resolve(_ success: Bool) async throws {
        for _ in 0..<300 {
            if !waiting.isEmpty {
                waiting.removeFirst().resume(returning: success)
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw CameraError.captureFailed
    }
}

@MainActor
final class CameraPerformanceTests: XCTestCase {
    private func shot(_ tag: Int = 1, aspect: PhotoAspect = .standard) throws -> CapturedFile {
        let bytes = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try TestScene.draw(),
                                   [kCGImagePropertyOrientation: tag] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        var controls = CameraControls()
        controls.bias = Float(tag) / 10
        return CapturedFile(data: bytes as Data, before: controls,
                            geometry: CameraGeometry(mirrored: [2, 4, 5, 7].contains(tag), aspect: aspect))
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw CameraError.captureFailed
    }

    func testLearningOnlyCommitsOnceAfterManualSaveRetry() async throws {
        let library = ControlledLibrary()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let model = CameraViewModel(defaults: defaults, library: library, store: PreferenceStore(directory: directory))
        let taste = model.personalization
        taste.setEnabled(true)
        let file = try shot()
        await model.receive(file, behavior: .review, start: 0)
        let editor = try XCTUnwrap(model.editor)
        editor.history.adjust(.contrast, to: -10)
        let choice = SaveChoice.both(editor.history.current)
        model.save(choice)
        try await library.resolve(false)
        try await waitUntil { !model.busy }
        XCTAssertTrue(taste.profile.axes.isEmpty)
        model.message = nil
        model.save(choice)
        model.save(choice)
        try await library.resolve(true)
        try await waitUntil { !model.busy }
        await taste.waitForUpdates()
        XCTAssertEqual(taste.profile[TasteAxis.manual(.contrast)].mass, 1)
        model.openRecent()
        try await waitUntil { !model.importing }
        let reopened = try XCTUnwrap(model.editor)
        reopened.history.adjust(.warmth, to: 14)
        model.save(.edited(reopened.history.current))
        try await library.resolve(true)
        try await waitUntil { !model.busy }
        await taste.waitForUpdates()
        XCTAssertEqual(taste.profile.axes.count, 1)
    }

    func testAutomaticSavesRetakesAndDelayedCompletionAfterResetAreSilent() async throws {
        let library = ControlledLibrary()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let model = CameraViewModel(defaults: defaults, library: library, store: PreferenceStore(directory: directory))
        let taste = model.personalization
        taste.setEnabled(true)
        var file = try shot()
        file.alignedChoice = (try XCTUnwrap(taste.ticket), 1)
        for behavior in [CaptureBehavior.quick, .saveAndReview] {
            let task = Task { await model.receive(file, behavior: behavior, start: 0) }
            try await library.resolve(true)
            await task.value
            if let editor = model.editor {
                editor.history.adjust(.warmth, to: 18)
                model.retake()
            }
            await taste.waitForUpdates()
            XCTAssertTrue(taste.profile.axes.isEmpty)
        }
        await model.receive(file, behavior: .review, start: 0)
        model.save(.original)
        taste.reset()
        taste.setEnabled(true)
        try await library.resolve(true)
        try await waitUntil { !model.busy }
        await taste.waitForUpdates()
        XCTAssertTrue(taste.profile.axes.isEmpty)
        file.alignedChoice = (try XCTUnwrap(taste.ticket), -1)
        await model.receive(file, behavior: .review, start: 0)
        model.save(.original)
        try await library.resolve(true)
        try await waitUntil { !model.busy }
        await taste.waitForUpdates()
        XCTAssertEqual(taste.profile[TasteAxis.framing].mean, -1)
    }

    func testSaveFeedbackWaitsForTheActualWriteIncludingRetry() async throws {
        let library = ControlledLibrary()
        let model = CameraViewModel(library: library)
        let original = try shot()
        let active = Task { await model.receive(original, behavior: .quick, start: 0) }
        try await waitUntil { model.pendingCount == 1 }
        XCTAssertEqual(model.completedSaves, 0)
        try await library.resolve(false)
        await active.value
        XCTAssertEqual(model.completedSaves, 0)
        XCTAssertTrue(model.saveNotice.isEmpty)
        model.save(.both(EditRecipe()))
        XCTAssertEqual(model.completedSaves, 0)
        try await library.resolve(true)
        try await waitUntil { !model.busy }
        XCTAssertEqual(model.completedSaves, 1)
        XCTAssertEqual(model.saveNotice, "Both photos saved")
    }

    func testQuickAllowsNextShotWhileWritingAndBoundsBacklog() async throws {
        let library = ControlledLibrary()
        let model = CameraViewModel(library: library)
        let first = try shot(6), second = try shot(7, aspect: .square)
        let active = Task { await model.receive(first, behavior: .quick, start: 0) }
        try await waitUntil { model.pendingCount == 1 }
        XCTAssertFalse(model.busy)
        XCTAssertTrue(model.hasCapacity)
        XCTAssertNil(model.editor)
        await model.receive(second, behavior: .quick, start: 0)
        XCTAssertEqual(model.pendingCount, 2)
        XCTAssertFalse(model.hasCapacity)
        model.loadExisting { first }
        XCTAssertFalse(model.importing)
        try await library.resolve(true)
        try await waitUntil { model.pendingCount == 1 }
        XCTAssertTrue(model.hasCapacity)
        XCTAssertEqual(model.recent?.file.data, first.data)
        try await library.resolve(true)
        await active.value
        let calls = await library.calls
        XCTAssertEqual(calls.map(\.sequence), [1, 2])
        XCTAssertEqual(calls.map(\.data), [first.data, second.data])
        XCTAssertEqual(calls.map(\.geometry), [first.geometry, second.geometry])
        XCTAssertEqual(calls.map { $0.before?.bias }, [0.6, 0.7])
        XCTAssertFalse(model.hasPending)
        XCTAssertEqual(model.recent?.file.data, second.data)
    }

    func testTwoFailuresAreRecoveredInOrderWithoutDuplicateWrites() async throws {
        let library = ControlledLibrary()
        let model = CameraViewModel(library: library)
        let first = try shot(8), second = try shot(2)
        let active = Task { await model.receive(first, behavior: .quick, start: 0) }
        try await waitUntil { model.pendingCount == 1 }
        await model.receive(second, behavior: .quick, start: 0)
        try await library.resolve(false)
        try await library.resolve(false)
        await active.value
        XCTAssertEqual(model.photo?.original, first.data)
        XCTAssertFalse(model.hasCapacity)
        XCTAssertTrue(model.needsLibrarySettings)
        model.message = nil
        model.save(.original)
        model.save(.original)
        try await library.resolve(true)
        try await waitUntil { model.photo?.original == second.data && !model.busy }
        XCTAssertEqual(model.originalState, .failed)
        XCTAssertNotNil(model.message)
        model.message = nil
        model.save(.original)
        try await library.resolve(true)
        try await waitUntil { model.file == nil }
        let calls = await library.calls
        XCTAssertEqual(calls.map(\.sequence), [1, 2, 1, 2])
        XCTAssertEqual(model.recent?.file.data, second.data)
    }

    func testOlderRetryCannotOverwriteNewerThumbnail() async throws {
        let library = ControlledLibrary()
        let model = CameraViewModel(library: library)
        let first = try shot(2), second = try shot(6)
        let active = Task { await model.receive(first, behavior: .quick, start: 0) }
        try await waitUntil { model.pendingCount == 1 }
        await model.receive(second, behavior: .quick, start: 0)
        try await library.resolve(false)
        try await library.resolve(true)
        await active.value
        XCTAssertEqual(model.recent?.file.data, second.data)
        XCTAssertEqual(model.file?.data, first.data)
        model.message = nil
        model.save(.original)
        try await library.resolve(true)
        try await waitUntil { !model.busy }
        XCTAssertEqual(model.recent?.file.data, second.data)
    }

    func testSaveAndReviewCanCloseBeforeCommitAndStillRecover() async throws {
        let library = ControlledLibrary()
        let model = CameraViewModel(library: library)
        let file = try shot(5)
        let active = Task { await model.receive(file, behavior: .saveAndReview, start: 0) }
        try await waitUntil { model.photo != nil && !model.busy }
        XCTAssertEqual(model.originalState, .saving)
        model.save(.original)
        model.retake()
        XCTAssertNil(model.photo)
        XCTAssertTrue(model.hasCapacity)
        try await library.resolve(false)
        await active.value
        XCTAssertEqual(model.photo?.original, file.data)
        XCTAssertEqual(model.originalState, .failed)
        let calls = await library.calls
        XCTAssertEqual(calls.count, 1)
    }

    func testDetachedCommitDoesNotMarkNextReviewSaved() async throws {
        let library = ControlledLibrary()
        let model = CameraViewModel(library: library)
        let first = try shot(), second = try shot(4)
        let active = Task { await model.receive(first, behavior: .saveAndReview, start: 0) }
        try await waitUntil { model.photo != nil && !model.busy }
        model.retake()
        await model.receive(second, behavior: .saveAndReview, start: 0)
        try await library.resolve(true)
        try await waitUntil { model.pendingCount == 1 }
        XCTAssertEqual(model.originalState, .saving)
        XCTAssertEqual(model.photo?.original, second.data)
        try await library.resolve(true)
        await active.value
        XCTAssertEqual(model.originalState, .saved)
        XCTAssertEqual(model.recent?.file.data, second.data)
    }

    func testPressureRestrictsAdmissionWithoutEvictingOriginal() async throws {
        let library = ControlledLibrary()
        let model = CameraViewModel(library: library)
        let file = try shot()
        let active = Task { await model.receive(file, behavior: .quick, start: 0) }
        try await waitUntil { model.pendingCount == 1 }
        model.memoryWarning()
        XCTAssertFalse(model.hasCapacity)
        try await library.resolve(false)
        await active.value
        XCTAssertEqual(model.file?.data, file.data)
        XCTAssertTrue(model.originalState.canSave)
    }

    func testReviewUpgradesPreserveEXIFMirrorFrameAndIdentity() async throws {
        for tag in 1...8 {
            let file = try shot(tag, aspect: .square)
            let initial = try file.review(initial: true)
            XCTAssertTrue(initial.needsUpgrade)
            XCTAssertEqual(max(initial.fullPreview.width, initial.fullPreview.height), 768)
            let editor = PhotoEditor(photo: initial)
            await editor.prepare()
            XCTAssertFalse(editor.preparing)
            XCTAssertEqual(editor.photo.id, initial.id)
            XCTAssertEqual(editor.photo.original, file.data)
            XCTAssertEqual(editor.photo.geometry, file.geometry)
            XCTAssertEqual(editor.photo.intent.bias, initial.intent.bias)
            XCTAssertEqual(editor.photo.preview.width, 900)
            XCTAssertEqual(editor.photo.preview.height, 900)
            XCTAssertEqual(editor.photo.fullPreview.width, tag >= 5 ? 1200 : 900)
            let a = try XCTUnwrap(LumaGrid(initial.preview))
            let b = try XCTUnwrap(LumaGrid(editor.photo.preview))
            let mean = zip(a.values, b.values).reduce(0.0) { $0 + abs($1.0 - $1.1) } / Double(a.values.count)
            XCTAssertLessThan(mean, 0.025)
        }
    }

    func testRetakeAndCancellationRejectObsoleteUpgrade() async throws {
        let model = CameraViewModel()
        let first = try shot(), second = try shot(7)
        await model.receive(first, behavior: .review, start: 0)
        let old = try XCTUnwrap(model.editor)
        let work = Task { await old.analyze() }
        work.cancel()
        model.retake()
        await model.receive(second, behavior: .review, start: 0)
        await work.value
        XCTAssertNil(old.report)
        XCTAssertTrue(old.photo.needsUpgrade)
        let next = try XCTUnwrap(model.editor)
        next.replacePreview(try first.review())
        XCTAssertTrue(next.photo.needsUpgrade)
        XCTAssertEqual(next.photo.original, second.data)
        XCTAssertTrue(model.originalState.canSave)
    }

    func testModeChangesDuringInitializationNeverEnableEarlySampling() async {
        let model = CameraViewModel()
        model.viewport = CGSize(width: 300, height: 400)
        for mode in [CameraMode.guide, .photo, .coach, .photo] {
            model.mode = mode
            await Task.yield()
            XCTAssertFalse(model.analysisEligible)
            XCTAssertFalse(model.canShoot)
            XCTAssertNil(model.target)
            XCTAssertFalse(model.checking)
        }
        XCTAssertEqual(model.mode, .photo)
    }

    func testReusedVisionRequestsStopOnInvalidationAndAcceptNextRotation() async throws {
        // Exercise synchronous Vision on a serial frame queue, as in the app.
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue(label: "Framer.tests.frames", qos: .userInitiated).async {
                continuation.resume(with: Result { try Self.exerciseDetector() })
            }
        }
    }

    private nonisolated static func exerciseDetector() throws {
        let detector = VisionAnalyzer()
        var storage: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 640, 480, kCVPixelFormatType_32BGRA, nil, &storage), kCVReturnSuccess)
        let buffer = try XCTUnwrap(storage)
        CVPixelBufferLockBaseAddress(buffer, [])
        memset(CVPixelBufferGetBaseAddress(buffer), 128, CVPixelBufferGetDataSize(buffer))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let viewport = CGSize(width: 360, height: 480)
        let original = try detector.analyze(buffer, viewport: viewport)
        XCTAssertEqual(original.imageSize, CGSize(width: 480, height: 640))
        var checks = 0
        XCTAssertThrowsError(try detector.analyze(buffer, viewport: viewport) {
            checks += 1
            return checks < 2
        }) { XCTAssertTrue($0 is CancellationError) }
        let changed = try detector.analyze(buffer, viewport: CGSize(width: 480, height: 270),
                                          geometry: CameraGeometry(orientation: .landscapeRight, mirrored: true))
        XCTAssertEqual(changed.imageSize, CGSize(width: 640, height: 480))
        XCTAssertTrue(changed.failures.isEmpty)
        XCTAssertTrue(changed.subjects.isEmpty)
    }

    func testTwentyQuickCapturesKeepOnlyTwoWritesOutstanding() async throws {
        let library = ControlledLibrary()
        let model = CameraViewModel(library: library)
        let file = try shot()
        let first = Task { await model.receive(file, behavior: .quick, start: 0) }
        try await waitUntil { model.pendingCount == 1 }
        for _ in 2...20 {
            XCTAssertTrue(model.hasCapacity)
            await model.receive(file, behavior: .quick, start: 0)
            XCTAssertFalse(model.hasCapacity)
            XCTAssertEqual(model.pendingCount, 2)
            try await library.resolve(true)
            try await waitUntil { model.pendingCount == 1 }
        }
        try await library.resolve(true)
        await first.value
        let calls = await library.calls
        XCTAssertEqual(calls.map(\.sequence), Array(1...20))
        XCTAssertEqual(model.recent?.file.sequence, 20)
        XCTAssertFalse(model.hasPending)
        XCTAssertNil(model.photo)
    }

    func testFrameBudgetRespondsToCostHeatAndSaving() {
        var budget = FrameBudget()
        budget.completed(in: 0.01)
        XCTAssertLessThan(budget.minimumInterval(thermal: .nominal, saving: false), 0.25)
        XCTAssertEqual(budget.minimumInterval(thermal: .serious, saving: false), 0.5)
        XCTAssertEqual(budget.minimumInterval(thermal: .nominal, saving: true), 0.5)
        XCTAssertEqual(budget.minimumInterval(thermal: .critical, saving: false), .infinity)
        for _ in 1...10 { budget.completed(in: 0.2) }
        XCTAssertEqual(budget.minimumInterval(thermal: .nominal, saving: false), 0.5)
    }

    func testRecentTimingsBoundedAndPercentilesUseRollingWindow() {
        var samples = CameraPerformance.Samples()
        for n in 1...80 { samples.add(Double(n)) }
        XCTAssertEqual(samples.values.count, 60)
        XCTAssertEqual(samples.values.first, 21)
        XCTAssertTrue(samples.summary.contains("Median 50.5"))
        XCTAssertTrue(samples.summary.contains("p95 77.0"))
    }
}
#endif
