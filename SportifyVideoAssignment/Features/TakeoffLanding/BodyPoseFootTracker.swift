import CoreVideo
import Foundation
import ImageIO
import Vision

/// Vision adapter: turns one video frame into a `PoseFrameSample`.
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

    /// Returns both ankles' and the hips' normalised heights for the most
    /// confidently seen person, or nil when nobody is visible. Individual
    /// joints may be missing; the detector handles partial samples.
    func sample(from pixelBuffer: CVPixelBuffer, moment: FrameMoment) -> PoseFrameSample? {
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

        func joint(
            _ name: VNHumanBodyPoseObservation.JointName,
            in observation: VNHumanBodyPoseObservation
        ) -> Double? {
            guard let point = try? observation.recognizedPoint(name),
                  point.confidence >= 0.1
            else { return nil }
            return Double(point.location.y)
        }

        func jointX(
            _ name: VNHumanBodyPoseObservation.JointName,
            in observation: VNHumanBodyPoseObservation
        ) -> Double? {
            guard let point = try? observation.recognizedPoint(name),
                  point.confidence >= 0.1
            else { return nil }
            return Double(point.location.x)
        }

        func jointConfidence(
            _ name: VNHumanBodyPoseObservation.JointName,
            in observation: VNHumanBodyPoseObservation
        ) -> Double? {
            guard let point = try? observation.recognizedPoint(name) else {
                return nil
            }
            return Double(point.confidence)
        }

        // With several people in frame, follow the one whose ankles are
        // seen most confidently; the athlete is the subject of the video.
        var best: (score: Float, sample: PoseFrameSample)?
        for observation in observations {
            let left = joint(.leftAnkle, in: observation)
            let right = joint(.rightAnkle, in: observation)
            guard left != nil || right != nil else { continue }
            let hips = [joint(.leftHip, in: observation), joint(.rightHip, in: observation)]
                .compactMap { $0 }
            let sample = PoseFrameSample(
                moment: moment,
                leftAnkleY: left,
                rightAnkleY: right,
                hipY: hips.isEmpty ? nil : hips.reduce(0, +) / Double(hips.count),
                leftAnkleX: jointX(.leftAnkle, in: observation),
                rightAnkleX: jointX(.rightAnkle, in: observation),
                leftKneeY: joint(.leftKnee, in: observation),
                rightKneeY: joint(.rightKnee, in: observation),
                leftAnkleConfidence: jointConfidence(.leftAnkle, in: observation),
                rightAnkleConfidence: jointConfidence(.rightAnkle, in: observation)
            )
            let score = [try? observation.recognizedPoint(.leftAnkle),
                         try? observation.recognizedPoint(.rightAnkle)]
                .compactMap { $0?.confidence }
                .min() ?? 0
            if best == nil || score > best!.score {
                best = (score, sample)
            }
        }
        return best?.sample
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
