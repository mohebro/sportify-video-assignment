import AVFoundation
import CoreVideo
import Foundation

/// One decoded frame, handed to the analysis code while streaming.
///
/// The pixel buffer is only guaranteed to be valid during the handler call;
/// convert it to an image (see `FrameImageConverter`) to keep a frame.
struct ExtractedFrame {
    let moment: FrameMoment
    let pixelBuffer: CVPixelBuffer
    /// Carries the presentation timestamp for stateful Vision requests
    /// (trajectory detection); valid only during the handler call.
    let sampleBuffer: CMSampleBuffer
}

enum VideoFrameExtractorError: LocalizedError {
    case noVideoTrack
    case readerFailed(String)

    var errorDescription: String? {
        switch self {
        case .noVideoTrack:
            return "The selected file has no video track."
        case .readerFailed(let message):
            return "Could not read the video: \(message)"
        }
    }
}

/// Streams every frame of a video file, in order, exactly once.
///
/// Why `AVAssetReader` and not `AVAssetImageGenerator`: the assignment needs
/// *every* frame with its exact index, and the reader decodes sequentially
/// without seeking, so no frame is skipped or duplicated and the index is a
/// simple counter. Frames are handed over one at a time and never retained,
/// which keeps memory flat no matter how long the video is.
struct VideoFrameExtractor {
    func metadata(for url: URL) async throws -> VideoMetadata {
        let asset = AVURLAsset(url: url)
        let track = try await videoTrack(of: asset)
        let duration = try await asset.load(.duration)
        // Loaded one by one: the variadic multi-property `load` needs iOS 17,
        // and this project targets iOS 16.
        let frameRate = try await track.load(.nominalFrameRate)
        let naturalSize = try await track.load(.naturalSize)
        let preferredTransform = try await track.load(.preferredTransform)
        let displaySize = naturalSize.applying(preferredTransform)
        return VideoMetadata(
            durationSeconds: duration.seconds,
            nominalFrameRate: Double(frameRate),
            naturalSize: naturalSize,
            displaySize: CGSize(
                width: abs(displaySize.width),
                height: abs(displaySize.height)
            ),
            preferredTransform: preferredTransform
        )
    }

    /// Decodes all frames and calls `handler` for each, in presentation order.
    ///
    /// - Parameter progress: called with a value in `0...1` as decoding advances.
    /// - Returns: the number of frames decoded.
    @discardableResult
    func processFrames(
        in url: URL,
        progress: ((Double) -> Void)? = nil,
        handler: (ExtractedFrame) throws -> Void
    ) async throws -> Int {
        let asset = AVURLAsset(url: url)
        let track = try await videoTrack(of: asset)
        let durationSeconds = try await asset.load(.duration).seconds

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ]
        )
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw VideoFrameExtractorError.readerFailed("reader cannot add track output")
        }
        reader.add(output)
        guard reader.startReading() else {
            throw VideoFrameExtractorError.readerFailed(
                reader.error?.localizedDescription ?? "reader failed to start"
            )
        }

        var frameIndex = 0
        var firstPresentationTime: CMTime?

        while reader.status == .reading {
            try Task.checkCancellation()
            guard let sampleBuffer = output.copyNextSampleBuffer() else { break }
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
                continue
            }

            let presentationTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            if firstPresentationTime == nil {
                firstPresentationTime = presentationTime
            }
            let origin = firstPresentationTime ?? presentationTime
            let timestampSeconds = CMTimeSubtract(presentationTime, origin).seconds

            let frame = ExtractedFrame(
                moment: FrameMoment(
                    frameIndex: frameIndex,
                    timestampSeconds: timestampSeconds
                ),
                pixelBuffer: pixelBuffer,
                sampleBuffer: sampleBuffer
            )

            var handlerError: Error?
            autoreleasepool {
                do {
                    try handler(frame)
                } catch {
                    handlerError = error
                }
            }
            if let handlerError {
                reader.cancelReading()
                throw handlerError
            }

            frameIndex += 1
            if frameIndex % 10 == 0, durationSeconds > 0 {
                progress?(min(timestampSeconds / durationSeconds, 1))
            }
        }

        if reader.status == .failed {
            throw VideoFrameExtractorError.readerFailed(
                reader.error?.localizedDescription ?? "unknown reader error"
            )
        }

        progress?(1)
        return frameIndex
    }

    private func videoTrack(of asset: AVURLAsset) async throws -> AVAssetTrack {
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard let track = tracks.first else {
            throw VideoFrameExtractorError.noVideoTrack
        }
        return track
    }
}
