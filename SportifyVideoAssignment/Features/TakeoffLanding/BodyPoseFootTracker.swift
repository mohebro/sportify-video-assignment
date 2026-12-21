import CoreVideo
import Foundation
import ImageIO
import Vision

/// Vision adapter: turns one video frame into a `FootHeightSample`.
///
/// Kept separate from `TakeoffLandingDetector` so the detection logic stays
/// pure and unit-testable with synthetic signals, and so the pose source
/// could later be swapped (for example a Core ML model) without touching
/// the algorithm.
struct BodyPoseFootTracker {
    /// Orientation of the raw pixel buffers, derived from the video track's
    /// preferred transform. Vision needs it to report joints in display
    /// coordinates; without it a portrait video would be analysed sideways.
    let orientation: CGImagePropertyOrientation

    init(preferredTransform: CGAffineTransform) {
        orientation = Self.orientation(for: preferredTransform)
    }

    /// Returns the lower ankle's normalised height, or nil when no person
    /// with a confident ankle is visible in this frame. Missing samples are
    /// expected (occlusion, motion blur) and handled by the detector.
    func sample(from pixelBuffer: CVPixelBuffer, moment: FrameMoment) -> FootHeightSample? {
        let request = VNDetectHumanBodyPoseRequest()
        let handler = VNImageRequestHandler(
            cvPixelBuffer: pixelBuffer,
            orientation: orientation,
            options: [:]
        )
        do {
            try handler.perform([request])
        } catch {
            return nil
        }
        guard let observations = request.results, !observations.isEmpty else {
            return nil
        }

        // With several people in frame, follow the one whose ankles are
        // seen most confidently; the athlete is the subject of the video.
        var best: (confidence: Float, lowestAnkleY: Double)?
        for observation in observations {
            // Either ankle may be occluded (side view, rope, other leg);
            // use whichever are visible rather than dropping the frame.
            let ankles = [VNHumanBodyPoseObservation.JointName.leftAnkle, .rightAnkle]
                .compactMap { try? observation.recognizedPoint($0) }
                .filter { $0.confidence >= 0.1 }
            guard let lowest = ankles.map(\.location.y).min(),
                  let confidence = ankles.map(\.confidence).min()
            else { continue }
            if best == nil || confidence > best!.confidence {
                best = (confidence, Double(lowest))
            }
        }
        guard let best else { return nil }
        return FootHeightSample(moment: moment, lowestAnkleY: best.lowestAnkleY)
    }

    static func orientation(
        for transform: CGAffineTransform
    ) -> CGImagePropertyOrientation {
        switch (transform.a, transform.b, transform.c, transform.d) {
        case (0, 1, -1, 0):
            return .right
        case (0, -1, 1, 0):
            return .left
        case (-1, 0, 0, -1):
            return .down
        default:
            return .up
        }
    }
}
