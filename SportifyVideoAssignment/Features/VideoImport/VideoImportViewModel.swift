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
    /// Incremented on every new import or cancellation. Only the task whose
    /// generation is still current may publish results, so a superseded
    /// import can never overwrite the state of the one that replaced it.
    private var generation = 0

    /// Imports a video from a URL the app can already read
    /// (a Photos copy in the temporary directory). The copy is deleted
    /// when processing finishes: the assignment videos are confidential
    /// and must not linger in the sandbox.
    func importVideo(at url: URL) {
        let current = beginImport(fileName: url.lastPathComponent)
        processingTask = Task {
            await run(generation: current) {
                try await self.process(url: url, generation: current)
            }
        }
    }

    /// Imports a video picked from Files. The copy into the sandbox runs
    /// off the main actor so a large file cannot freeze the UI, while
    /// security-scoped access is held for the whole copy.
    func importFile(at url: URL) {
        let current = beginImport(fileName: url.lastPathComponent)
        processingTask = Task {
            await run(generation: current) {
                let copy = try await Task.detached(priority: .userInitiated) {
                    let accessing = url.startAccessingSecurityScopedResource()
                    defer {
                        if accessing {
                            url.stopAccessingSecurityScopedResource()
                        }
                    }
                    let destination = FileManager.default.temporaryDirectory
                        .appendingPathComponent(UUID().uuidString)
                        .appendingPathExtension(url.pathExtension)
                    try FileManager.default.copyItem(at: url, to: destination)
                    return destination
                }.value
                try await self.process(url: copy, generation: current)
            }
        }
    }

    func cancelProcessing() {
        generation += 1
        processingTask?.cancel()
        isProcessing = false
    }

    private func beginImport(fileName: String) -> Int {
        processingTask?.cancel()
        generation += 1
        self.fileName = fileName
        metadata = nil
        frameCount = nil
        firstFrameImage = nil
        progress = 0
        errorMessage = nil
        isProcessing = true
        return generation
    }

    private func run(
        generation current: Int,
        operation: () async throws -> Void
    ) async {
        do {
            try await operation()
        } catch is CancellationError {
            // A newer import replaced this one; stay silent.
        } catch {
            if current == generation {
                errorMessage = error.localizedDescription
            }
        }
        if current == generation {
            isProcessing = false
        }
    }

    private func process(url: URL, generation current: Int) async throws {
        // The temporary copy belongs to this import alone and is removed
        // however processing ends: success, failure, or cancellation.
        defer { try? FileManager.default.removeItem(at: url) }

        let metadata = try await extractor.metadata(for: url)
        guard current == generation else { return }
        self.metadata = metadata

        let firstFrame = FirstFrameBox()
        let count = try await extractor.processFrames(
            in: url,
            progress: { [weak self] value in
                Task { @MainActor in
                    guard let self, current == self.generation else { return }
                    // Progress callbacks may land out of order; never go back.
                    self.progress = max(self.progress, value)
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
        guard current == generation else { return }
        frameCount = count
        firstFrameImage = firstFrame.image
    }
}

/// Mutable box so the streaming handler can hand the first frame back
/// without capturing a `var` across concurrency domains.
private final class FirstFrameBox {
    var image: UIImage?
}
