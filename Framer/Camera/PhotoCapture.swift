import AVFoundation
import ImageIO
import Photos

// One delegate per shot. AVFoundation delivers callbacks in order. Wait
// for the terminal callback, including failures before processing begins.
final class PhotoCapture: NSObject, AVCapturePhotoCaptureDelegate {
    private let completion: CheckedContinuation<Data, Error>
    private var result: Result<Data, Error> = .failure(CameraError.captureFailed)

    init(_ completion: CheckedContinuation<Data, Error>) {
        self.completion = completion
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        if let error { result = .failure(error) }
        else if let data = photo.fileDataRepresentation() { result = .success(data) }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor settings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        if let error { completion.resume(throwing: error) }
        else { completion.resume(with: result) }
    }
}

struct ReviewPhoto: Sendable {
    let original: Data
    let preview: CGImage

    init(data: Data) throws {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 2048
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { throw CameraError.captureFailed }
        original = data
        preview = image
    }

    func save() async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw CameraError.libraryDenied }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: .photo, data: original, options: nil)
        }
    }
}
