import AVFoundation
import ImageIO
import Photos

// One delegate per shot. AVFoundation delivers callbacks in order. Wait
// for the terminal callback, including failures before processing begins.
final class PhotoCapture: NSObject, AVCapturePhotoCaptureDelegate {
    struct Delivery: Sendable {
        let data: Data
        let time: Double
    }

    private let submitted: Double
    private let completion: CheckedContinuation<Delivery, Error>
    private var result: Result<Delivery, Error> = .failure(CameraError.captureFailed)

    init(_ completion: CheckedContinuation<Delivery, Error>, submitted: Double) {
        self.submitted = submitted
        self.completion = completion
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        if let error { result = .failure(error); return }
        let delivered = CameraPerformance.now
        CameraPerformance.record(.delivery, since: submitted, until: delivered)
        let timing = CameraPerformance.Interval("Full photo representation")
        defer { timing.end(.processing) }
        if let data = photo.fileDataRepresentation() {
            result = .success(Delivery(data: data, time: delivered))
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor settings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        if let error { completion.resume(throwing: error) }
        else { completion.resume(with: result) }
    }
}

enum SaveChoice: Sendable {
    case original, edited(EditRecipe), both(EditRecipe)

    var recipe: EditRecipe? {
        switch self {
        case .original: nil
        case .edited(let recipe), .both(let recipe): recipe
        }
    }

    func resources(original: Data, edited: Data?) throws -> [Data] {
        if case .original = self { return [original] }
        guard let edited else { throw EditError.encode }
        if case .both = self { return [original, edited] }
        return [edited]
    }
}

extension SaveChoice {
    var includesOriginal: Bool {
        if case .edited = self { return false }
        return true
    }
}

struct CapturedFile: Sendable {
    let data: Data
    let before: CameraControls?
    var intent = PhotoIntent()
    var geometry: CameraGeometry?
    var submittedAt: Double?
    var deliveredAt: Double?
    var sequence = 0
    var alignedChoice: (ticket: UUID, span: Double)?

    func review(initial: Bool = false) throws -> ReviewPhoto {
        try ReviewPhoto(data: data, before: before, intent: intent, geometry: geometry, initial: initial)
    }
}

struct ReviewPhoto: Sendable, Identifiable {
    let id: UUID
    let needsUpgrade: Bool
    let original: Data
    let preview: CGImage
    let fullPreview: CGImage
    let metadata: StillMetadata
    let before: CameraControls?
    let intent: PhotoIntent
    let editable: Bool
    let geometry: CameraGeometry?
    let framed: Bool

    init(data: Data, before: CameraControls? = nil, intent: PhotoIntent = PhotoIntent(),
         geometry: CameraGeometry? = nil, initial: Bool = false, id: UUID = UUID()) throws {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0
        else { throw CameraError.captureFailed }
        self.id = id
        self.before = before
        self.geometry = geometry
        metadata = StillMetadata(source: source)
        let sizeInFile = metadata.dimensions
        needsUpgrade = initial && max(sizeInFile.width, sizeInFile.height) > 1024
        let image = try PhotoRenderer.thumbnail(source, limit: needsUpgrade ? 768 : 2048)
        self.intent = PhotoIntent(guided: intent.guided, idea: intent.idea,
                                  bias: before.map { Double($0.bias) } ?? metadata.bias ?? intent.bias)
        editable = PhotoRenderer.supports(source)
        original = data
        fullPreview = image
        let size = CGSize(width: image.width, height: image.height)
        let rect = CameraGeometry.frame(in: size, ratio: geometry?.ratio)
        // Decide whether a frame exists from the file dimensions. Thumbnail
        // rounding must not introduce a new crop or export option on upgrade.
        let swap = (sizeInFile.width > sizeInFile.height) != (image.width > image.height)
        let upright = swap ? CGSize(width: sizeInFile.height, height: sizeInFile.width) : sizeInFile
        framed = editable && CameraGeometry.frame(in: upright, ratio: geometry?.ratio).size != upright
        if framed {
            guard let crop = image.cropping(to: rect) else { throw EditError.render }
            preview = crop
        } else { preview = image }
    }
}

struct RecentPhoto: Sendable {
    let file: CapturedFile
    let thumbnail: CGImage?
}

protocol PhotoWriting: Sendable {
    func save(_ file: CapturedFile, choice: SaveChoice) async throws -> RecentPhoto
}

actor PhotoLibraryWriter: PhotoWriting {
    func save(_ file: CapturedFile, choice: SaveChoice) async throws -> RecentPhoto {
        var status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if status == .notDetermined { status = await PHPhotoLibrary.requestAuthorization(for: .addOnly) }
        guard status == .authorized || status == .limited else { throw CameraError.libraryDenied }
        let edited = try choice.recipe.map { recipe in
            let timing = CameraPerformance.Interval("Full resolution export")
            defer { timing.end(.export) }
            return try autoreleasepool {
                try PhotoExport.jpeg(original: file.data, recipe: recipe, frameRatio: file.geometry?.ratio)
            }
        }
        let resources = try choice.resources(original: file.data, edited: edited)
        try Task.checkCancellation()
        do {
            let timing = CameraPerformance.Interval("Photos transaction")
            defer { timing.end(.transaction) }
            try await PHPhotoLibrary.shared().performChanges {
                for data in resources {
                    PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
                }
            }
        }
        // Thumbnail decoding must never turn a committed asset into a retry.
        let last = edited.map { CapturedFile(data: $0, before: nil) } ?? file
        let source = CGImageSourceCreateWithData(last.data as CFData, nil)
        return RecentPhoto(file: last, thumbnail: source.flatMap { try? PhotoRenderer.thumbnail($0, limit: 128) })
    }
}
