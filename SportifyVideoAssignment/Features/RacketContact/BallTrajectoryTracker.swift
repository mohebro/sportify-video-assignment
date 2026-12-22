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
    private var latestByID: [UUID: VNTrajectoryObservation] = [:]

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
        // The same trajectory is reported again on later frames with a
        // growing time range; keep only the latest observation per uuid
        // and collect points at the end, or the same point re-enters
        // with shifted frame mapping and corrupts the detector input.
        for observation in request.results ?? [] {
            latestByID[observation.uuid] = observation
        }
    }

    /// Ball points from the final observation of each trajectory,
    /// deduplicated by frame.
    func collectPoints() -> [BallPoint] {
        var byFrame: [Int: BallPoint] = [:]
        // Frame interval from the streamed moments, for anchoring
        // trajectory points in time.
        let intervals = zip(moments.dropFirst(), moments).map {
            $0.timestampSeconds - $1.timestampSeconds
        }.filter { $0 > 0 }.sorted()
        let frameInterval = intervals.isEmpty
            ? 1.0 / 30.0
            : intervals[intervals.count / 2]
        for observation in latestByID.values {
            // VNPoint carries no timestamp. The observation is
            // reported on the current frame, so its last point
            // belongs to the end of its time range; earlier points
            // are laid back at the real frame interval instead of
            // being stretched over the whole range, which shifted
            // them against the frame images.
            let range = observation.timeRange
            let end = range.start.seconds + range.duration.seconds
            let lastOffset = observation.detectedPoints.count - 1
            for (offset, point) in observation.detectedPoints.enumerated() {
                let time = end
                    - Double(lastOffset - offset) * frameInterval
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
                if let existing = byFrame[nearest.frameIndex],
                   existing.confidence >= ballPoint.confidence {
                    continue
                }
                byFrame[nearest.frameIndex] = ballPoint
            }
        }
        return byFrame.values.sorted {
            $0.moment.frameIndex < $1.moment.frameIndex
        }
    }
}
