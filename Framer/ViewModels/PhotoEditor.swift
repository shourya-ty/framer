import Foundation
import Observation
import ImageIO
import UniformTypeIdentifiers

actor ReviewWorker {
    private var base: CGImage?
    private var id: UUID?
    private var small: CGImage?
    private var thumbnailID: UUID?
    // The strip and expanded browser share at most one set of small tiles.
    private var tiles: [(recipe: EditRecipe, image: CGImage)] = []

    func decode(_ file: CapturedFile, imported: Bool = false) throws -> ReviewPhoto {
        try Task.checkCancellation()
        if imported {
            guard let source = CGImageSourceCreateWithData(file.data as CFData, nil),
                  PhotoRenderer.supports(source), CGImageSourceGetStatus(source) == .statusComplete
            else { throw EditError.unsupported }
        }
        let timing = CameraPerformance.Interval("Decode initial preview")
        defer { timing.end(imported ? nil : .initial) }
        let result = try autoreleasepool { try file.review(initial: !imported) }
        try Task.checkCancellation()
        return result
    }

    func upgrade(_ photo: ReviewPhoto) throws -> ReviewPhoto {
        try Task.checkCancellation()
        let timing = CameraPerformance.Interval("Decode editing source")
        defer { timing.end(.upgrade) }
        return try autoreleasepool {
            try ReviewPhoto(data: photo.original, before: photo.before, intent: photo.intent,
                            geometry: photo.geometry, id: photo.id)
        }
    }

    func releaseCaches() {
        if base != nil || small != nil { PhotoRenderer.clearCaches() }
        id = nil
        base = nil
        thumbnailID = nil
        tiles.removeAll()
        small = nil
    }

    func analyze(_ photo: ReviewPhoto) throws -> EditReport {
        try Task.checkCancellation()
        let timing = CameraPerformance.Interval("Review recommendations")
        defer { timing.end(.advice) }
        return try autoreleasepool { try StyleAdvisor.evaluate(photo.preview, intent: photo.intent) }
    }

    func thumbnail(_ photo: ReviewPhoto, recipe: EditRecipe) throws -> CGImage {
        try Task.checkCancellation()
        if thumbnailID == photo.id, let match = tiles.first(where: { $0.recipe == recipe }) {
            return match.image
        }
        let timing = CameraPerformance.Interval("Render style thumbnail")
        defer { timing.end(.tile) }
        if thumbnailID != photo.id {
            small = try PhotoRenderer.resized(photo.preview, limit: 168)
            thumbnailID = photo.id
            tiles.removeAll()
        }
        guard let small else { throw EditError.render }
        let result = try PhotoRenderer.render(small, recipe: recipe)
        try Task.checkCancellation()
        if tiles.count == 10 { tiles.removeFirst() }
        tiles.append((recipe, result))
        return result
    }

    func preview(_ photo: ReviewPhoto, recipe: EditRecipe) throws -> CGImage {
        try Task.checkCancellation()
        if id != photo.id {
            base = try PhotoRenderer.resized(photo.preview, limit: 1440)
            id = photo.id
        }
        guard let base else { throw EditError.render }
        return try PhotoRenderer.render(base, recipe: recipe)
    }

    #if DEBUG
    func sample(_ url: URL?) throws -> ReviewPhoto {
        if let url {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return try ReviewPhoto(data: Data(contentsOf: url))
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw EditError.encode }
        CGImageDestinationAddImage(destination, try TestScene.draw(), nil)
        guard CGImageDestinationFinalize(destination) else { throw EditError.encode }
        return try ReviewPhoto(data: data as Data)
    }
    #endif
}

@Observable @MainActor
final class PhotoEditor {
    struct Request: Equatable {
        let id: UUID
        let recipe: EditRecipe
    }

    private(set) var photo: ReviewPhoto
    private(set) var preparing: Bool
    private static let sourceDecoder = ReviewWorker()
    private static let assessor = ReviewWorker()
    private let renderer = ReviewWorker()
    private var baseline: EditReport?
    private var ranked: EditReport?
    private let taste: Personalization?
    let ticket: UUID?
    private var activeProfile: PhotographyProfile? {
        guard let ticket, ticket == taste?.ticket else { return nil }
        return taste?.profile
    }
    var report: EditReport? { activeProfile == nil ? baseline : ranked ?? baseline }

    func suggestedAmount(_ goal: EditSuggestion.Goal) -> Double? {
        activeProfile?[TasteAxis.amount(goal)].strength
    }

    func learningSignal(recipe: EditRecipe?, span: Double?) -> PreferenceSignal {
        let committed = trying == nil && history.current == recipe ? recipe : nil
        let keptFrame = recipe == nil || recipe?.crop == .frame
        return PreferenceSignal(span: keptFrame ? span : nil, recipe: committed,
                                offered: report?.options.map(\.goal) ?? [], starred: report?.recommendation?.goal)
    }
    private(set) var analysisFailed = false
    private(set) var rendered: CGImage?
    private(set) var previewMS: Double?
    private(set) var completed: Request?
    private(set) var failure: Request?
    var history = EditHistory()
    var trying: EditSuggestion?
    let thumbnails = ReviewWorker()

    init(photo: ReviewPhoto, taste: Personalization? = nil) {
        self.taste = taste
        ticket = taste?.ticket
        self.photo = photo
        preparing = photo.needsUpgrade
    }

    func releaseCaches() async {
        await renderer.releaseCaches()
        await thumbnails.releaseCaches()
    }

    func prepare() async {
        guard preparing, !Task.isCancelled else { return }
        let next = try? await Self.sourceDecoder.upgrade(photo)
        guard !Task.isCancelled else { return }
        // Both representations come from the same encoded file. Retain
        // the authentic smaller preview if the larger decode failed.
        if let next { replacePreview(next) }
        preparing = false
    }

    func replacePreview(_ next: ReviewPhoto) {
        guard !Task.isCancelled, preparing, next.id == photo.id, !next.needsUpgrade,
              photo.geometry == next.geometry, photo.framed == next.framed else { return }
        photo = next
    }

    var request: Request { Request(id: photo.id, recipe: trying?.recipe ?? history.current) }
    var ready: Bool { request.recipe.isOriginal || completed == request }
    var current: CGImage {
        request.recipe.isOriginal || failure == request ? photo.preview : rendered ?? photo.preview
    }

    func apply() {
        guard let trying, ready else { return }
        history.apply(trying.recipe)
        self.trying = nil
    }

    func trackDrag(_ began: Bool) {
        if began { history.beginDrag() } else { history.endDrag() }
    }

    func preview(_ idea: EditSuggestion) {
        trying = EditSuggestion(goal: idea.goal, recipe: history.current.selecting(idea),
                                effect: idea.effect, evidence: idea.evidence, limitation: idea.limitation)
    }

    func choose(_ idea: EditSuggestion?) {
        trying = nil
        if let idea { history.apply(history.current.selecting(idea)) }
        else { history.reset() }
    }

    func analyze() async {
        await prepare()
        guard !Task.isCancelled, photo.editable, report == nil, !analysisFailed else { return }
        do {
            let result = try await Self.assessor.analyze(photo)
            try Task.checkCancellation()
            baseline = result
            ranked = activeProfile?.looks(result)
        } catch {
            if !Task.isCancelled { analysisFailed = true }
        }
    }

    func render(_ work: Request) async {
        guard work == request, !ready else { return }
        failure = nil
        do {
            // SwiftUI cancels superseded tasks. Check again on the serial
            // renderer so a long slider drag does not queue obsolete frames.
            try Task.checkCancellation()
            let started = ProcessInfo.processInfo.systemUptime
            let image = try await renderer.preview(photo, recipe: work.recipe)
            accept(image, for: work)
            if completed == work { previewMS = (ProcessInfo.processInfo.systemUptime - started) * 1000 }
        } catch {
            if !Task.isCancelled && work == request { failure = work }
        }
    }

    func accept(_ image: CGImage, for work: Request) {
        guard !Task.isCancelled, work == request else { return }
        completed = work
        rendered = image
    }
}
