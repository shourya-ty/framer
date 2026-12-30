import XCTest
@testable import Framer

final class PersonalizationTests: XCTestCase {
    typealias Goal = EditSuggestion.Goal
    let warmth = TasteAxis.manual(.warmth)

    private func idea(_ goal: Goal) -> EditSuggestion {
        var recipe = EditRecipe()
        recipe[.warmth] = goal == .film ? 8 : -5
        recipe[.contrast] = goal == .film ? -12 : 12
        return EditSuggestion(goal: goal, recipe: recipe, effect: "", evidence: "", limitation: "")
    }

    private func saved(_ amount: Double = 0.6) -> PreferenceSignal {
        var edit = EditRecipe().selecting(idea(.film))
        edit.setAmount(amount)
        return PreferenceSignal(recipe: edit, offered: [.cinematic, .film])
    }

    private func learned(_ n: Int = 10, signal: PreferenceSignal? = nil) -> PhotographyProfile {
        var profile = PhotographyProfile()
        for i in 0..<n { profile.learn(signal ?? saved(), now: Double(i * 100)) }
        return profile
    }

    private func report(_ margin: Double = 0.01) -> EditReport {
        let grid = LumaGrid(rgb: { _, _ in SIMD3(repeating: 0.5) })
        let photo = PhotoAssessment(metrics: grid.measure(.frame, subject: nil), subjects: [], learned: nil)
        let a = EditEvidence(photo: photo, grid: grid)
        return EditReport(original: a, suggestions: [idea(.cinematic)], evaluated: 2,
                          options: [idea(.cinematic), idea(.film)],
                          merits: [.cinematic: 0.74, .film: 0.74 - margin])
    }

    func testNeutralAndInsufficientEvidencePreserveOrderAndStar() {
        for profile in [PhotographyProfile(), learned(3)] {
            XCTAssertTrue(profile.summary.isEmpty)
            let result = profile.looks(report())
            XCTAssertEqual(result.options.map(\.goal), [.cinematic, .film])
            XCTAssertEqual(result.recommendation?.goal, .cinematic)
        }
        XCTAssertFalse(learned(4).summary.isEmpty)
    }

    func testCompetingChoicesAndExposureDiscount() {
        let recipe = EditRecipe().selecting(idea(.film))
        let first = PreferenceSignal(recipe: recipe, offered: [.film, .moody])
        XCTAssertLessThan(first.weight, saved().weight)
        XCTAssertEqual(first.edits[TasteAxis.look(.moody)], 0)
        XCTAssertNil(first.edits[TasteAxis.look(.mono)])
        XCTAssertNil(PreferenceSignal(recipe: recipe, offered: [.film]).edits[TasteAxis.look(.film)])
    }

    func testIgnoreTinyNeutralOverriddenAndCorrectiveChanges() {
        var edit = EditRecipe()
        edit[.exposure] = -0.5
        edit[.highlights] = -25
        edit[.warmth] = 3
        XCTAssertTrue(PreferenceSignal(recipe: edit).edits.isEmpty)
        XCTAssertTrue(PreferenceSignal(recipe: edit.selecting(idea(.light))).edits.isEmpty)
        edit[.contrast] = 0
        var film = edit.selecting(idea(.film))
        film[.contrast] = 0
        XCTAssertTrue(PreferenceSignal(recipe: film, offered: [.film, .mono]).edits.isEmpty)
        XCTAssertTrue(saved(0).edits.isEmpty)
    }

    func testManualDirectionIsRelativeAndSeparatedByStyle() {
        var edit = EditRecipe()
        edit[.warmth] = 14
        XCTAssertEqual(PreferenceSignal(recipe: edit).edits[warmth], 1)
        edit = edit.selecting(idea(.film))
        edit[.warmth] = 0
        let signal = PreferenceSignal(recipe: edit, offered: [.film])
        XCTAssertEqual(signal.edits[TasteAxis.manual(.warmth, .film)], -1)
        XCTAssertNil(signal.edits[warmth])
        XCTAssertEqual(edit.selecting(idea(.moody))[.warmth], 0)
    }

    func testBurstIsOneVoteAndGuideIsIndependent() {
        var profile = PhotographyProfile()
        for i in 0..<80 { profile.learn(saved(), now: Double(i)) }
        XCTAssertEqual(profile[TasteAxis.look(.film)].mass, 1)
        for i in 0..<10 { profile.learn(PreferenceSignal(span: -1), now: Double(i * 100)) }
        XCTAssertEqual(profile[TasteAxis.look(.film)].mass, 1)
        XCTAssertLessThan(profile[TasteAxis.framing].influence, 0)
    }

    func testConflictDecayAndReversal() {
        var profile = learned(12, signal: PreferenceSignal(span: 1))
        for i in 12..<19 { profile.learn(PreferenceSignal(span: -1), now: Double(i * 100)) }
        XCTAssertTrue(profile.summary.isEmpty)
        for i in 19..<60 { profile.learn(PreferenceSignal(span: -1), now: Double(i * 100)) }
        XCTAssertLessThan(profile[TasteAxis.framing].influence, -0.6)
        XCTAssertTrue(profile.valid)
    }

    func testIntensityRequiresConsistencyAndNeverChangesRecipe() {
        var profile = learned()
        let key = TasteAxis.amount(.film)
        XCTAssertEqual(profile[key].strength, 0.6)
        let result = profile.looks(report())
        XCTAssertEqual(result.options.first?.goal, .film)
        let initial = EditRecipe()
        XCTAssertTrue(initial.isOriginal)
        XCTAssertEqual(initial.selecting(result.options.first).amount, 1)
        for i in 10..<19 { profile.learn(saved(1), now: Double(i * 100)) }
        XCTAssertNil(profile[key].strength)
    }

    func testNearTieCanMoveWithoutHidingChoicesOrForcingStar() {
        let profile = learned()
        let ranked = profile.looks(report())
        XCTAssertEqual(ranked.options.map(\.goal), [.film, .cinematic])
        XCTAssertEqual(ranked.recommendation?.goal, .film)
        XCTAssertLessThanOrEqual(profile.bonus(idea(.film)), 0.07)
        var keep = report()
        keep.suggestions = []
        XCTAssertNil(profile.looks(keep).recommendation)
        XCTAssertEqual(profile.looks(report(0.08)).options.first?.goal, .cinematic)
        var below = report()
        below.merits = [.cinematic: 0.70, .film: 0.68]
        XCTAssertEqual(profile.looks(below).recommendation?.goal, .cinematic)
    }

    func testFixAndRejectedLookRemainProtected() {
        var base = report()
        base.options = [idea(.light), idea(.cinematic)]
        base.suggestions = [idea(.light)]
        base.rejected = [idea(.film)]
        let result = learned().looks(base)
        XCTAssertEqual(result.recommendation?.goal, .light)
        XCTAssertEqual(result.options.map(\.goal), [.light, .cinematic])
    }

    func testRankingCostAndProfileSize() throws {
        let base = report()
        let profile = learned()
        let start = ProcessInfo.processInfo.systemUptime
        for _ in 0..<1000 { XCTAssertEqual(profile.looks(base).options.count, 2) }
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - start, 1)
        XCTAssertLessThan(try JSONEncoder().encode(profile).count, 2048)
    }
}

@MainActor
final class PreferenceStoreTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let suite = UUID().uuidString
    private var defaults: UserDefaults { UserDefaults(suiteName: suite)! }
    private var url: URL { directory.appendingPathComponent("LocalPreferences/photography.json") }

    override func setUp() async throws {
        let folder = directory
        let name = suite
        addTeardownBlock {
            try? FileManager.default.removeItem(at: folder)
            UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
        }
    }

    private func controller() -> Personalization {
        Personalization(defaults: defaults, store: PreferenceStore(directory: directory))
    }

    private func submit(_ taste: Personalization, _ index: Int = 1, now: Double = 100) {
        taste.accept(PreferenceSignal(span: 1), ticket: taste.ticket, source: Data([UInt8(index)]),
                     output: Data([UInt8(index + 100)]), now: now)
    }

    func testOptInPauseAndRestore() async {
        let taste = controller()
        XCTAssertFalse(taste.enabled)
        submit(taste)
        await taste.waitForUpdates()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        taste.setEnabled(true)
        submit(taste)
        await taste.waitForUpdates()
        XCTAssertNil(taste.error)
        XCTAssertEqual(taste.profile[TasteAxis.framing].mass, 0.75)
        let old = taste.ticket
        taste.setEnabled(false)
        XCTAssertTrue(taste.profile.axes.isEmpty)
        let next = controller()
        XCTAssertFalse(next.enabled)
        next.setEnabled(true)
        next.accept(PreferenceSignal(span: -1), ticket: old, source: Data([4]), output: Data([5]), now: 500)
        await next.waitForUpdates()
        XCTAssertEqual(next.profile[TasteAxis.framing].mass, 0.75)
    }

    func testDedupSourceAndExportAcrossLongIntervals() async {
        let taste = controller()
        taste.setEnabled(true)
        submit(taste)
        submit(taste, now: 300)
        submit(taste, 101, now: 500)
        await taste.waitForUpdates()
        XCTAssertEqual(taste.profile[TasteAxis.framing].mass, 0.75)
    }

    func testConcurrentResetDeletesAndInvalidatesOutstandingWork() async {
        let taste = controller()
        taste.setEnabled(true)
        submit(taste)
        await taste.waitForUpdates()
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        let ticket = taste.ticket
        for i in 2..<40 { submit(taste, i, now: Double(i * 100)) }
        taste.reset()
        taste.setEnabled(true)
        taste.accept(PreferenceSignal(span: 1), ticket: ticket, source: Data(), output: Data())
        await taste.waitForUpdates()
        XCTAssertTrue(taste.profile.axes.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertNil(taste.error)
    }

    func testCorruptInvalidAndUnknownVersionReturnNeutral() async throws {
        let store = PreferenceStore(directory: directory)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var p = PhotographyProfile()
        p.learn(PreferenceSignal(span: 1), now: 50)
        let other = try JSONEncoder().encode(PreferenceStore.Record(version: 2, profile: p))
        p.axes[TasteAxis.framing]?.mass = -1
        let invalid = try JSONEncoder().encode(PreferenceStore.Record(profile: p))
        for bytes in [Data("broken".utf8), other, invalid] {
            try bytes.write(to: url)
            let restored = try await store.load()
            XCTAssertTrue(restored.axes.isEmpty)
        }
        let recovered = try await store.record(PreferenceSignal(span: -1), source: 1, output: 2, now: 200)
        XCTAssertEqual(recovered[TasteAxis.framing].mean, -1)
        let record = try JSONDecoder().decode(PreferenceStore.Record.self, from: Data(contentsOf: url))
        XCTAssertEqual(record.version, 1)
        XCTAssertEqual(record.profile.axes.count, 1)
    }

    #if DEBUG
    func testLearnedIntensityRequiresActionAndRespectsOverrides() async throws {
        let taste = controller()
        taste.setEnabled(true)
        var treatment = EditRecipe()
        treatment[.contrast] = 18
        treatment[.warmth] = 7
        let look = EditSuggestion(goal: .film, recipe: treatment, effect: "", evidence: "", limitation: "")
        var saved = EditRecipe().selecting(look)
        saved.setAmount(0.65)
        let signal = PreferenceSignal(recipe: saved, offered: [.natural, .film])
        for i in 1...6 {
            taste.accept(signal, ticket: taste.ticket, source: Data([UInt8(i)]),
                         output: Data([UInt8(20 + i)]), now: Double(i * 120))
        }
        await taste.waitForUpdates()
        let photo = try await ReviewWorker().sample(nil)
        let editor = PhotoEditor(photo: photo, taste: taste)
        XCTAssertTrue(editor.history.current.isOriginal)
        editor.choose(look)
        XCTAssertEqual(editor.history.current.amount, 1)
        editor.history.adjust(.warmth, to: 0)
        let amount = try XCTUnwrap(editor.suggestedAmount(.film))
        XCTAssertEqual(amount, 0.65)
        editor.history.intensity(amount)
        XCTAssertEqual(editor.history.current[.warmth], 0)
        editor.history.adjust(.left, to: 12)
        XCTAssertNil(editor.learningSignal(recipe: editor.history.current, span: 1).span)
        taste.setEnabled(false)
        XCTAssertNil(editor.suggestedAmount(.film))
    }

    func testTemporaryPreviewCancellationAndStaleEditor() async throws {
        let taste = controller()
        taste.setEnabled(true)
        let photo = try await ReviewWorker().sample(nil)
        let editor = PhotoEditor(photo: photo, taste: taste)
        var recipe = EditRecipe()
        recipe[.contrast] = 9
        let look = EditSuggestion(goal: .film, recipe: recipe, effect: "", evidence: "", limitation: "")
        editor.preview(look)
        XCTAssertTrue(editor.learningSignal(recipe: editor.request.recipe, span: nil).edits.isEmpty)
        editor.trying = nil
        editor.choose(look)
        editor.choose(nil)
        XCTAssertTrue(editor.learningSignal(recipe: editor.request.recipe, span: nil).edits.isEmpty)
        editor.history.adjust(.warmth, to: 7)
        let signal = editor.learningSignal(recipe: editor.history.current, span: nil)
        XCTAssertFalse(signal.edits.isEmpty)
        taste.reset()
        taste.setEnabled(true)
        taste.accept(signal, ticket: editor.ticket, source: Data([1]), output: Data([2]))
        await taste.waitForUpdates()
        XCTAssertTrue(taste.profile.axes.isEmpty)
    }
    #endif
}
