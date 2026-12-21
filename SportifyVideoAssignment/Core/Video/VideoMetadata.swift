import CoreGraphics
import Foundation

/// The facts about an imported video that the analysis and UI need.
struct VideoMetadata: Equatable {
    let durationSeconds: Double
    let nominalFrameRate: Double
    /// Size of the stored frames, before rotation is applied.
    let naturalSize: CGSize
    /// Size as the viewer sees it, after the track's preferred transform.
    let displaySize: CGSize
    /// Rotation to apply so frames appear upright.
    let preferredTransform: CGAffineTransform

    /// Rough frame count from duration × frame rate. The extractor counts
    /// the real frames while processing; this is only for display upfront.
    var estimatedFrameCount: Int {
        guard nominalFrameRate > 0 else { return 0 }
        return Int((durationSeconds * nominalFrameRate).rounded())
    }

    var durationText: String {
        FrameTiming.formattedTimestamp(seconds: durationSeconds)
    }

    var frameRateText: String {
        String(format: "%.2f fps", nominalFrameRate)
    }

    var resolutionText: String {
        "\(Int(displaySize.width)) × \(Int(displaySize.height))"
    }
}
