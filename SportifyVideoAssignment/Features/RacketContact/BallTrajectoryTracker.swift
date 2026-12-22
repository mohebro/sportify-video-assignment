import CoreMedia
import Foundation
import ImageIO
import Vision

/// Vision adapter for Task 2: collects ball trajectory points with
/// `VNDetectTrajectoriesRequest`, which is built to find small objects
/// moving on parabolic paths from frame differences. Each bounce
/// starts a new trajectory observation.
///
/// Stateful: one tracker instance is fed every frame in order. Points
/// are mapped back to frame moments by timestamp. Requires a real
/// device, like body pose; the simulator has no model weights.
final class BallTrajectoryTracker {
    private let request: VNDetectTrajectoriesRequest
    private let handler = VNSequenceRequestHandler()
    private let orientation: CGImagePropertyOrientation
    private var moments: [FrameMoment] = []
    private(set) var points: [BallPoint] = []

    init(preferredTransform: CGAffineTransform) {
        orientation = BodyPoseFootTracker.orientation(for: preferredTransform)
        request = VNDetectTrajectoriesRequest(
            frameAnalysisSpacing: .zero,
            trajectoryLength: 5
        )
        // Wide, relative size band for a ball: excludes the player and
        // racket without being tuned to one video's ball size.
        request.objectMinimumNormalizedRadius = 0.002
        request.objectMaximumNormalizedRadius = 0.05
    }

    func process(sampleBuffer: CMSampleBuffer, moment: FrameMoment) {
        moments.append(moment)
        do {
            try handler.perform(
                [request], on: sampleBuffer, orientation: orientation
            )
        } catch {
            return
        }
        guard let observations = request.results else { return }
        for observation in observations {
            // VNPoint carries no timestamp; spread the points evenly
            // over the observation's time range instead.
            let range = observation.timeRange
            let count = max(1, observation.detectedPoints.count - 1)
            for (offset, point) in observation.detectedPoints.enumerated() {
                let time = range.start.seconds
                    + range.duration.seconds * Double(offset) / Double(count)
                guard let nearest = moments.min(by: {
                    abs($0.timestampSeconds - time)
                        < abs($1.timestampSeconds - time)
                }) else { continue }
                let ballPoint = BallPoint(
                    moment: nearest,
                    x: Double(point.location.x),
                    y: Double(point.location.y),
                    confidence: Double(observation.confidence)
                )
                if !points.contains(ballPoint) {
                    points.append(ballPoint)
                }
            }
        }
        points.sort { $0.moment.frameIndex < $1.moment.frameIndex }
    }
}
