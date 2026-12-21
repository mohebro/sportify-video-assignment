import Combine
import Foundation
import UIKit

@MainActor
final class VideoImportViewModel: ObservableObject {
    @Published private(set) var fileName: String?
    @Published private(set) var metadata: VideoMetadata?
    @Published private(set) var frameCount: Int?
    @Published private(set) var firstFrameImage: UIImage?
    @Published private(set) var progress: Double = 0
    @Published private(set) var isProcessing = false
    @Published var errorMessage: String?

    private let extractor = VideoFrameExtractor()
    private var processingTask: Task<Void, Never>?

    /// Imports a video from a URL the app can already read
    /// (a Photos copy in the temporary directory).
    func importVideo(at url: URL) {
        startProcessing(url: url)
    }

    /// Imports a video picked from Files, copying it into the sandbox first
    /// while security-scoped access is granted.
    func importFile(at url: URL) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer {
            if accessing {
                url.stopAccessingSecurityScopedResource()
            }
        }
        do {
            let copy = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(url.pathExtension)
            try FileManager.default.copyItem(at: url, to: copy)
            startProcessing(url: copy)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func cancelProcessing() {
        processingTask?.cancel()
    }

    private func startProcessing(url: URL) {
        processingTask?.cancel()
        fileName = url.lastPathComponent
        metadata = nil
        frameCount = nil
        firstFrameImage = nil
        progress = 0
        errorMessage = nil
        isProcessing = true

        processingTask = Task {
            do {
                let metadata = try await extractor.metadata(for: url)
                self.metadata = metadata

                let firstFrame = FirstFrameBox()
                let count = try await extractor.processFrames(
                    in: url,
                    progress: { value in
                        Task { @MainActor in
                            self.progress = value
                        }
                    },
                    handler: { frame in
                        if frame.moment.frameIndex == 0,
                           let cgImage = FrameImageConverter.cgImage(
                               from: frame.pixelBuffer,
                               preferredTransform: metadata.preferredTransform
                           ) {
                            firstFrame.image = UIImage(cgImage: cgImage)
                        }
                    }
                )
                frameCount = count
                firstFrameImage = firstFrame.image
            } catch is CancellationError {
                // A newer import replaced this one; stay silent.
            } catch {
                errorMessage = error.localizedDescription
            }
            isProcessing = false
        }
    }
}

/// Mutable box so the streaming handler can hand the first frame back
/// without capturing a `var` across concurrency domains.
private final class FirstFrameBox {
    var image: UIImage?
}
