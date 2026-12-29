#if DEBUG
import XCTest
import ImageIO
import UniformTypeIdentifiers
@testable import Framer

private actor TestLibrary: PhotoWriting {
    var failures: Int
    private(set) var calls: [Bool] = []

    init(failures: Int = 0) { self.failures = failures }

    func failNext() { failures = 1 }

    func save(_ file: CapturedFile, choice: SaveChoice) async throws -> RecentPhoto {
        calls.append(choice.includesOriginal)
        if failures > 0 {
            failures -= 1
            throw CameraError.libraryDenied
        }
        return RecentPhoto(file: file, thumbnail: nil)
    }
}

@MainActor
final class CameraWorkflowTests: XCTestCase {
    private func sample(orientation: Int = 1) throws -> CapturedFile {
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try TestScene.draw(),
                                   [kCGImagePropertyOrientation: orientation] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return CapturedFile(data: data as Data, before: nil)
    }

    private func settle(_ model: CameraViewModel) async throws {
        for _ in 0..<250 {
            if !model.busy && !model.importing { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Workflow timed out")
    }

    func testDefaultAndPersistentPreferencesAndReset() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let model = CameraViewModel(defaults: defaults)
        XCTAssertEqual(model.mode, .coach)
        XCTAssertEqual(model.preferences.behavior, .review)
        model.preferences = CameraPreferences(startingMode: .guide, behavior: .quick, aspect: .square,
            grid: true, level: true, haptics: false, mirror: false, captureSuggestions: false)
        model.timerSeconds = 10
        model.mode = .photo
        let next = CameraViewModel(defaults: defaults)
        XCTAssertEqual(next.mode, .guide)
        XCTAssertEqual(next.preferences, model.preferences)
        XCTAssertEqual(next.timerSeconds, 0)
        XCTAssertNil(next.undoChange)
        next.resetPreferences()
        XCTAssertEqual(next.mode, .coach)
        XCTAssertEqual(CameraPreferences.read(from: defaults), CameraPreferences())
    }

    func testBehaviorMatrixAndInFlightGuard() {
        XCTAssertFalse(CaptureBehavior.review.automatic)
        XCTAssertTrue(CaptureBehavior.review.opensReview)
        XCTAssertTrue(CaptureBehavior.saveAndReview.automatic)
        XCTAssertTrue(CaptureBehavior.saveAndReview.opensReview)
        XCTAssertFalse(CaptureBehavior.quick.opensReview)
        var state = OriginalState.unsaved
        XCTAssertTrue(state.begin())
        XCTAssertFalse(state.begin())
        state.complete(success: false)
        XCTAssertTrue(state.begin())
        state.complete(success: true)
        XCTAssertFalse(state.begin())
        state.complete(success: false)
        XCTAssertEqual(state, .saved)
    }

    func testReviewDoesNotSaveUntilExplicitRequest() async throws {
        let library = TestLibrary()
        let model = CameraViewModel(library: library)
        let file = try sample()
        await model.receive(file, behavior: .review, start: 0)
        XCTAssertEqual(model.photo?.original, file.data)
        XCTAssertNil(model.recent)
        XCTAssertEqual(model.originalState, .unsaved)
        model.save(.original)
        model.save(.original)
        model.retake()
        try await settle(model)
        let calls = await library.calls
        XCTAssertEqual(calls, [true])
        XCTAssertNil(model.photo)
        XCTAssertEqual(model.recent?.file.data, file.data)
    }

    func testSaveAndReviewCannotDuplicateOriginal() async throws {
        let library = TestLibrary()
        let model = CameraViewModel(library: library)
        let file = try sample()
        await model.receive(file, behavior: .saveAndReview, start: 0)
        XCTAssertEqual(model.photo?.original, file.data)
        XCTAssertEqual(model.originalState, .saved)
        model.save(.original)
        model.save(.both(EditRecipe()))
        XCTAssertFalse(model.busy)
        var edit = EditRecipe()
        edit[.contrast] = 12
        model.save(.edited(edit))
        try await settle(model)
        let calls = await library.calls
        XCTAssertEqual(calls, [true, false])
    }

    func testBothAutomaticWorkflowsRecoverPermissionFailureAndRetry() async throws {
        for behavior in [CaptureBehavior.quick, .saveAndReview] {
            let library = TestLibrary(failures: 1)
            let model = CameraViewModel(library: library)
            let file = try sample()
            await model.receive(file, behavior: behavior, start: 0)
            XCTAssertEqual(model.originalState, .failed)
            XCTAssertEqual(model.photo?.original, file.data)
            XCTAssertNil(model.recent)
            XCTAssertNotNil(model.message)
            model.message = nil
            model.save(.original)
            try await settle(model)
            XCTAssertEqual(model.recent?.file.data, file.data)
            XCTAssertNil(model.file)
            let calls = await library.calls
            XCTAssertEqual(calls.count, 2)
        }
    }

    func testRepeatedQuickShotsReleaseReviewAndReopenLastFrame() async throws {
        let library = TestLibrary()
        let model = CameraViewModel(library: library)
        var file = try sample()
        for aspect in PhotoAspect.allCases {
            file.geometry = CameraGeometry(aspect: aspect)
            await model.receive(file, behavior: .quick, start: 0)
            XCTAssertNil(model.photo)
            XCTAssertNil(model.file)
            XCTAssertFalse(model.busy)
            XCTAssertEqual(model.recent?.file.geometry?.aspect, aspect)
        }
        model.openRecent()
        try await settle(model)
        XCTAssertEqual(model.originalState, .existing)
        XCTAssertEqual(model.photo?.geometry?.aspect, .square)
        XCTAssertEqual(model.photo?.preview.width, model.photo?.preview.height)
        model.save(.original)
        XCTAssertFalse(model.busy)
        let calls = await library.calls
        XCTAssertEqual(calls.count, 4)
    }

    func testFailedQuickSaveLeavesEarlierThumbnailAndNewFileSeparate() async throws {
        let library = TestLibrary()
        let model = CameraViewModel(library: library)
        let first = try sample()
        await model.receive(first, behavior: .quick, start: 0)
        let second = try sample(orientation: 6)
        await library.failNext()
        await model.receive(second, behavior: .quick, start: 0)
        XCTAssertTrue(model.needsLibrarySettings)
        XCTAssertEqual(model.recent?.file.data, first.data)
        XCTAssertEqual(model.photo?.original, second.data)
        model.message = nil
        model.retake()
        XCTAssertFalse(model.needsLibrarySettings)
        XCTAssertEqual(model.recent?.file.data, first.data)
    }

    func testUndecodableCaptureStillHasOriginalRecovery() async {
        let model = CameraViewModel(library: TestLibrary())
        let data = Data([1, 2, 3])
        await model.receive(CapturedFile(data: data, before: nil), behavior: .review, start: 0)
        XCTAssertNil(model.photo)
        XCTAssertEqual(model.file?.data, data)
        XCTAssertTrue(model.originalState.canSave)
        XCTAssertNotNil(model.message)
    }

    func testImportedOriginalOrientationAndCancellation() async throws {
        let model = CameraViewModel(library: TestLibrary())
        let file = try sample(orientation: 8)
        model.loadExisting {
            try? await Task.sleep(for: .seconds(1))
            return file
        }
        await Task.yield()
        model.cancelImport()
        await Task.yield()
        XCTAssertFalse(model.importing)
        XCTAssertNil(model.photo)
        XCTAssertNil(model.message)
        model.loadExisting { file }
        try await settle(model)
        XCTAssertEqual(model.photo?.preview.width, 1200)
        XCTAssertEqual(model.photo?.preview.height, 900)
        XCTAssertEqual(model.photo?.original, file.data)
        XCTAssertEqual(model.originalState, .existing)
        model.save(.original)
        XCTAssertFalse(model.busy)
        model.retake()
        XCTAssertNil(model.recent)
    }

    func testCorruptImportDoesNotReplaceRecent() async throws {
        let model = CameraViewModel(library: TestLibrary())
        let file = try sample()
        await model.receive(file, behavior: .quick, start: 0)
        model.loadExisting { CapturedFile(data: Data([0]), before: nil) }
        try await settle(model)
        XCTAssertNotNil(model.message)
        XCTAssertNil(model.photo)
        XCTAssertEqual(model.recent?.file.data, file.data)
    }

    func testCameraCapabilitiesRejectPriorFocusAndEV() {
        var rear = CameraControls()
        rear.device.id = "rear"
        rear.device.metering = true
        rear.device.autoExposure = true
        rear.exposure = -2...2
        let change = CameraChange(lensID: "rear", from: .bias(0), to: .bias(0.5))
        XCTAssertTrue(change.allowed(on: rear))
        XCTAssertTrue(rear.canMeterOrFocus)
        var front = CameraControls()
        front.front = true
        front.device.id = "front"
        XCTAssertFalse(change.allowed(on: front))
        XCTAssertFalse(front.canMeterOrFocus)
        XCTAssertEqual(front.flashModes, [.off])
        XCTAssertEqual(front.scale.clamped(3), 1)
    }

    func testGuideClearsOnTurnRatioChangeAndRapidModeChanges() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let model = CameraViewModel(defaults: defaults)
        let image = try TestScene.draw()
        let proposal = CandidateSearch().proposal(.frame, grid: try XCTUnwrap(LumaGrid(image)), subjects: [],
                                                  source: CGSize(width: 900, height: 1200))
        let opportunity = Opportunity(proposal: proposal, preview: image,
            assessment: PhotoAssessment(metrics: proposal.metrics, subjects: [], learned: nil), gain: 0)
        model.mode = .guide
        model.select(opportunity)
        XCTAssertNotNil(model.target)
        model.rotate(.landscapeLeft)
        XCTAssertEqual(model.guide.phase, .searching)
        XCTAssertNil(model.target)
        model.select(opportunity)
        model.rotate(.landscapeRight)
        XCTAssertNil(model.target)
        model.select(opportunity)
        model.preferences.aspect = .wide
        XCTAssertNil(model.target)
        for _ in 0..<8 {
            model.select(opportunity)
            model.mode = .photo
            model.mode = .coach
            model.mode = .guide
            XCTAssertNil(model.target)
            XCTAssertNil(model.alignment.region)
            XCTAssertNil(model.suggestion)
            XCTAssertFalse(model.ready)
        }
    }
}
#endif
