import Foundation

/// A single moment in a video, identified by its frame index and timestamp.
///
/// Frame indices are **0-based**: the first frame of the video is frame 0,
/// which matches how AVFoundation and Vision enumerate frames. The timestamp
/// is the frame's presentation time relative to the first frame, in seconds.
struct FrameMoment: Equatable, Identifiable {
    let frameIndex: Int
    let timestampSeconds: Double

    var id: Int { frameIndex }

    /// Timestamp with millisecond precision, e.g. `2.345 s`.
    var formattedTimestamp: String {
        FrameTiming.formattedTimestamp(seconds: timestampSeconds)
    }

    /// Short label used in the results UI, e.g. `Frame 70 · 2.333 s`.
    var displayLabel: String {
        "Frame \(frameIndex) · \(formattedTimestamp)"
    }
}

/// Pure conversions between frame indices and timestamps.
///
/// Kept free of AVFoundation types so the maths can be unit-tested without
/// a real video file. These conversions assume a constant frame rate; the
/// extractor itself always reports the real presentation timestamp of each
/// frame, so variable-frame-rate videos stay correct.
enum FrameTiming {
    static func timestampSeconds(frameIndex: Int, framesPerSecond: Double) -> Double {
        guard framesPerSecond > 0 else { return 0 }
        return Double(frameIndex) / framesPerSecond
    }

    static func frameIndex(timestampSeconds: Double, framesPerSecond: Double) -> Int {
        guard framesPerSecond > 0 else { return 0 }
        return Int((timestampSeconds * framesPerSecond).rounded())
    }

    static func formattedTimestamp(seconds: Double) -> String {
        String(format: "%.3f s", seconds)
    }
}
