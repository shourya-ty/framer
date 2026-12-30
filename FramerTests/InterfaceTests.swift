#if DEBUG
import XCTest
@testable import Framer

@MainActor
final class InterfaceTests: XCTestCase {
    func testModeStripRejectsShortDiagonalAndOutOfBoundsSwipes() {
        let left = CGSize(width: -48, height: 4)
        let right = CGSize(width: 48, height: -4)
        XCTAssertEqual(CameraMode.photo.swiped(left), .coach)
        XCTAssertEqual(CameraMode.coach.swiped(left), .guide)
        XCTAssertEqual(CameraMode.guide.swiped(left), .guide)
        XCTAssertEqual(CameraMode.guide.swiped(right), .coach)
        XCTAssertEqual(CameraMode.coach.swiped(right), .photo)
        XCTAssertEqual(CameraMode.photo.swiped(right), .photo)
        for mode in CameraMode.allCases {
            XCTAssertEqual(mode.swiped(CGSize(width: -60, height: 80)), mode)
            XCTAssertEqual(mode.swiped(CGSize(width: 12, height: 0)), mode)
            XCTAssertFalse(mode.instruction.isEmpty)
        }
    }

    func testVersionOnePreferencesSurviveIntroductionAndReset() throws {
        let domain = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let old = """
        {"startingMode":"Guide","behavior":"Save and Review","aspect":"3:2","grid":true,"level":true,
        "haptics":false,"mirror":false,"captureSuggestions":false}
        """
        defaults.set(Data(old.utf8), forKey: "camera.preferences.v1")
        defaults.set(true, forKey: "camera.introduction.v1")
        let model = CameraViewModel(defaults: defaults)
        XCTAssertEqual(model.mode, .guide)
        XCTAssertEqual(model.preferences, CameraPreferences(startingMode: .guide, behavior: .saveAndReview,
            aspect: .classic, grid: true, level: true, haptics: false, mirror: false, captureSuggestions: false))
        model.resetPreferences()
        XCTAssertEqual(CameraPreferences.read(from: defaults), CameraPreferences())
        XCTAssertTrue(defaults.bool(forKey: "camera.introduction.v1"))
    }

    func testSectionsRestoreEachControlWithoutCarryingComparison() {
        var panel = EditingWorkspace()
        XCTAssertEqual(panel.section, .review)
        XCTAssertNil(panel.control)
        panel.open(.tools)
        XCTAssertNil(panel.control)
        panel.open(.adjustment(.color))
        panel.select(.vibrance)
        panel.compare = true
        panel.open(.adjustment(.crop))
        XCTAssertFalse(panel.compare)
        panel.select(.bottom)
        panel.select(.exposure)
        XCTAssertEqual(panel.control, .bottom)
        panel.open(.adjustment(.color))
        XCTAssertEqual(panel.control, .vibrance)
        panel.open(.adjustment(.light))
        panel.select(.blackPoint)
        panel.open(.looks)
        panel.open(.adjustment(.light))
        XCTAssertEqual(panel.control, .blackPoint)
        panel.open(.adjustment(.crop))
        XCTAssertEqual(panel.control, .bottom)
        XCTAssertEqual(Set(EditGroup.allCases.flatMap(\.controls)), Set(EditControl.allCases))
    }

    func testImmersionAndComparisonReturnToTheSameTool() {
        var panel = EditingWorkspace()
        panel.open(.tools)
        panel.open(.adjustment(.light))
        XCTAssertEqual(panel.control, .exposure)
        panel.select(.shadows)
        panel.compare = true
        panel.immersive = true
        panel.back()
        XCTAssertFalse(panel.immersive)
        XCTAssertTrue(panel.compare)
        panel.back()
        XCTAssertFalse(panel.compare)
        XCTAssertEqual(panel.control, .shadows)
        panel.back()
        XCTAssertEqual(panel.section, .tools)
        panel.back()
        XCTAssertEqual(panel.section, .review)
        panel.open(.looks)
        panel.back()
        XCTAssertEqual(panel.section, .review)
    }

    func testSaveOffersAChoiceOnlyWhenBothOriginalAndCopyArePossible() {
        for state in [OriginalState.unsaved, .failed, .saving, .saved, .existing] {
            for framed in [false, true] {
                for edited in [false, true] {
                    let save = SavePresentation(state: state, framed: framed, edited: edited)
                    if state == .saving {
                        XCTAssertNil(save.route)
                    } else if edited || framed {
                        XCTAssertEqual(save.route, state.canSave ? .choose : .copy)
                        if state.protected { XCTAssertEqual(save.action, edited ? "Save Edited" : "Save Framed") }
                    } else {
                        XCTAssertEqual(save.route, state.canSave ? .original : nil)
                    }
                }
            }
        }
    }

    func testEveryRulerTracksDirectionQuantizationAndBounds() {
        for item in EditControl.allCases {
            let ruler = RulerScale(range: item.range, step: item.step)
            let origin = item.range.lowerBound
            XCTAssertEqual(ruler.moved(from: origin, translation: -ruler.spacing), origin + item.step, accuracy: 1e-8)
            XCTAssertEqual(ruler.moved(from: 0, translation: 0.4 * ruler.spacing), 0)
            XCTAssertEqual(ruler.moved(from: 0, translation: 1e5), origin)
            XCTAssertEqual(ruler.moved(from: 0, translation: -1e5), item.range.upperBound)
            XCTAssertTrue(ruler.crossedNeutral(from: item.step, to: 0))
            XCTAssertFalse(ruler.crossedNeutral(from: 0, to: item.step))
        }
    }

    func testRulerAccessibilityNamesUnitsNeutralAndModifiedState() {
        XCTAssertGreaterThanOrEqual(Studio.touch, 44)
        XCTAssertNil(Studio.motion(true))
        XCTAssertEqual(EditControl.exposure.spokenValue(-0.05), "-0.05 EV, modified")
        XCTAssertEqual(EditControl.straighten.spokenValue(0.1), "+0.1°, modified")
        XCTAssertEqual(EditControl.left.spokenValue(0), "0.0%, neutral")
        XCTAssertEqual(Set(EditControl.allCases.map(\.rawValue)).count, EditControl.allCases.count)
    }

    func testRulerDragEndsOnceAndStrengthUsesFullAsNeutral() async throws {
        let editor = PhotoEditor(photo: try await ReviewWorker().sample(nil))
        let scale = RulerScale(range: 0...100, step: 1, neutral: 100)
        var recipe = EditRecipe()
        recipe[.contrast] = 18
        editor.choose(EditSuggestion(goal: .film, recipe: recipe, effect: "", evidence: "", limitation: ""))
        editor.trackDrag(true)
        for tick in 1...63 {
            let next = scale.moved(from: 100, translation: CGFloat(tick) * scale.spacing)
            editor.history.intensity(next / 100)
        }
        editor.trackDrag(false)
        editor.trackDrag(false)
        XCTAssertEqual(editor.history.current.amount, 0.37)
        XCTAssertTrue(scale.crossedNeutral(from: 99, to: 100))
        editor.history.undo()
        XCTAssertEqual(editor.history.current.amount, 1)
        XCTAssertEqual(editor.history.current.style, .film)
        editor.history.undo()
        XCTAssertFalse(editor.history.canUndo)
    }

    func testPreviewAndCancelPreserveExplicitManualOverride() async throws {
        let editor = PhotoEditor(photo: try await ReviewWorker().sample(nil))
        var recipe = EditRecipe()
        recipe[.contrast] = 20
        recipe[.warmth] = 8
        let look = EditSuggestion(goal: .film, recipe: recipe, effect: "", evidence: "", limitation: "")
        editor.choose(look)
        editor.history.adjust(.warmth, to: 0)
        editor.history.intensity(0.5)
        let current = editor.request
        editor.preview(look)
        XCTAssertEqual(editor.request.recipe[.warmth], 0)
        XCTAssertEqual(editor.request.recipe[.contrast], 20)
        editor.trying = nil
        XCTAssertEqual(editor.request, current)
        editor.history.undo()
        XCTAssertEqual(editor.history.current.amount, 1)
    }

    func testGalleryReusesTilesOnlyUntilNewShotOrMemoryPressure() async throws {
        let worker = ReviewWorker()
        let photo = try await worker.sample(nil)
        let first = try await worker.thumbnail(photo, recipe: EditRecipe())
        let same = try await worker.thumbnail(photo, recipe: EditRecipe())
        XCTAssertTrue(first === same)
        let next = try await worker.sample(nil)
        let other = try await worker.thumbnail(next, recipe: EditRecipe())
        XCTAssertFalse(other === same)
        await worker.releaseCaches()
        let fresh = try await worker.thumbnail(next, recipe: EditRecipe())
        XCTAssertFalse(other === fresh)
        XCTAssertLessThanOrEqual(max(fresh.width, fresh.height), 168)
    }

    func testSaveActionsRespectPendingProtectedAndFailedOriginals() {
        for state in [OriginalState.saved, .existing] {
            XCTAssertNil(SavePresentation(state: state, framed: false, edited: false).action)
            let edit = SavePresentation(state: state, framed: true, edited: true)
            XCTAssertEqual(edit.route, .copy)
            XCTAssertEqual(edit.action, "Save Edited")
            XCTAssertTrue(edit.disclosure.contains("SDR JPEG"))
            XCTAssertFalse(edit.disclosure.contains("discards"))
        }
        XCTAssertNil(SavePresentation(state: .saving, framed: true, edited: true).action)
        XCTAssertEqual(SavePresentation(state: .failed, framed: false, edited: false).action, "Retry Original")
        XCTAssertEqual(SavePresentation(state: .unsaved, framed: false, edited: false).action, "Save Original")
        for edited in [false, true] {
            let copy = SavePresentation(state: .unsaved, framed: true, edited: edited)
            XCTAssertEqual(copy.copyTitle, edited ? "Save Edited" : "Save Framed")
            XCTAssertTrue(copy.originalWarning.contains(copy.copyTitle))
            XCTAssertTrue(copy.disclosure.contains("discards the unsaved original"))
            XCTAssertTrue(copy.copyDetails.contains("SDR JPEG"))
            XCTAssertTrue(copy.disclosure.contains("HDR"))
        }
    }

    func testClosingProtectsEditsAndFailedWritesButKeepsRetakeImmediate() {
        XCTAssertNil(SavePresentation(state: .unsaved, framed: true, edited: false).discardWarning)
        XCTAssertNotNil(SavePresentation(state: .failed, framed: false, edited: false).discardWarning)
        for state in [OriginalState.existing, .saved, .unsaved, .saving] {
            XCTAssertNotNil(SavePresentation(state: state, framed: false, edited: true).discardWarning)
        }
    }

    func testCoachDoesNotPromoteGenericVerdictsOrMissedSubjects() {
        let subject = CompositionScorer().measure(CGRect(x: 0.2, y: 0.3, width: 0.25, height: 0.25),
                                                  kind: .salient, confidence: 0.9)
        var metrics = SceneMetrics()
        let weak = PhotoAssessment(metrics: metrics, subjects: [], learned: nil)
        XCTAssertNil(CoachMessage(weak, angle: 8, misses: 0))
        metrics.contrast = 0.21
        metrics.localContrast = 0.1
        metrics.horizontalEdges = 0.8
        let value = PhotoAssessment(metrics: metrics, subjects: [subject], learned: nil, evidence: [])
        XCTAssertEqual(value.verdict, .promising)
        XCTAssertNil(CoachMessage(value, angle: 1, misses: 0))
        XCTAssertNil(CoachMessage(value, angle: 6, misses: 1))
        let cue = CoachMessage(value, angle: 6, misses: 0)
        XCTAssertEqual(cue?.canExplain, true)
        XCTAssertTrue(cue?.detail.contains("clockwise") == true)
    }

    func testCoachAcknowledgesStrongFramesWithoutInventingCorrections() {
        let grid = LumaGrid { x, _ in x % 8 < 4 ? 0.18 : 0.84 }
        let strong = PhotoAssessment(metrics: grid.measure(.frame), subjects: [],
                                     learned: AestheticSignal(overall: 0.9, utility: false))
        let cue = CoachMessage(strong, angle: 7, misses: 0)
        XCTAssertEqual(cue?.positive, true)
        XCTAssertEqual(cue?.title, "Strong shot")
        XCTAssertEqual(cue?.detail, strong.explanation)
    }
}
#endif
