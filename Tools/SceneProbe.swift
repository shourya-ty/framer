// Standalone experiment for macOS 27+. No connection to the camera or Framer target.
import Foundation
import FoundationModels
import ImageIO

@main
enum SceneProbe {
    static func main() async throws {
        guard #available(macOS 27, *) else { print("Image prompts require macOS 27."); return }
        let model = SystemLanguageModel.default
        guard case .available = model.availability else {
            print("On-device model unavailable", model.availability)
            return
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 512,
        ]
        for path in CommandLine.arguments.dropFirst() {
            let url = URL(fileURLWithPath: path)
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            else { print("Can't open", url.lastPathComponent); continue }
            let start = ProcessInfo.processInfo.systemUptime
            let session = LanguageModelSession(model: model)
            do {
                let answer = try await session.respond(
                    options: GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 96)
                ) {
                    Attachment(image)
                    """
                    Suggest one photograph within this image. Name two visible elements and their positions.
                    Explain in one sentence what their relationship adds. Say what to keep in view and which
                    edge to omit, if any. Only use visible evidence. If there is no clear idea, say SKIP.
                    """
                }
                let seconds = ProcessInfo.processInfo.systemUptime - start
                print(url.lastPathComponent, String(format: "%.2f s", seconds), answer.content)
            } catch { print(url.lastPathComponent, error) }
        }
    }
}
