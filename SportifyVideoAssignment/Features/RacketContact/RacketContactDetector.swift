import Foundation

/// One observed ball position, normalised coordinates, origin bottom-left.
struct BallPoint: Equatable {
    let moment: FrameMoment
    let x: Double
    let y: Double
    var confidence: Double = 1
}

struct RacketContactResult: Equatable {
    let bounce: FrameMoment
    let contact: FrameMoment
    let confidence: Double
}

/// Finds the first racket-ball contact after the bounce.
///
/// Between bounce and contact the ball is in free flight: horizontal
/// velocity is near-constant and vertical velocity changes smoothly
/// under gravity. Both the bounce and the racket break that parabola.
/// The bounce is the vertical-velocity sign change at the lowest part
/// of the trajectory; the contact is the first later point where the
/// velocity changes abruptly instead of following gravity.
///
/// Pure and independent of the trajectory source, so it can be tested
/// with synthetic parabolas at any frame rate. Durations are seconds,
/// thresholds are relative to the observed motion.
struct RacketContactDetector {
    /// Velocity is estimated over this window, in seconds.
    var velocityWindow = 0.05
    /// A velocity change larger than this fraction of the peak speed,
    /// within one window, counts as an impact rather than gravity.
    var impactFraction = 0.35

    func detect(points: [BallPoint]) -> RacketContactResult? {
        let sorted = Self.removingOutliers(
            points.sorted { $0.moment.frameIndex < $1.moment.frameIndex }
        )
        guard sorted.count >= 8 else { return nil }
        let velocities = velocities(of: sorted)
        let speeds = velocities
            .map { ($0.x * $0.x + $0.y * $0.y).squareRoot() }
            .sorted()
        // 95th percentile, not the maximum: one corrupted point
        // (wrong object early on) must not inflate the impact
        // threshold and hide the real contact.
        let peakSpeed = speeds[Int(0.95 * Double(speeds.count - 1))]
        guard peakSpeed > 0 else { return nil }

        // Bounce: falling to rising at a local height minimum. A global
        // ground band fails when the ball later falls out of frame, so
        // the minimum is judged in a ±0.1 s neighbourhood instead.
        let heightRange = (sorted.map(\.y).max() ?? 0)
            - (sorted.map(\.y).min() ?? 0)
        var bounceIndex: Int?
        for index in 1..<sorted.count {
            guard velocities[index - 1].y < 0, velocities[index].y >= 0
            else { continue }
            let centre = sorted[index].moment.timestampSeconds
            let neighbourhood = sorted.indices.filter {
                abs(sorted[$0].moment.timestampSeconds - centre) <= 0.1
            }
            guard let lowest = neighbourhood.min(by: {
                sorted[$0].y < sorted[$1].y
            }) else { continue }
            if sorted[index].y <= sorted[lowest].y + 0.05 * heightRange {
                // Report the lowest point itself, not the earlier
                // velocity sign change that smoothing can shift.
                bounceIndex = lowest
                break
            }
        }
        guard let bounce = bounceIndex else { return nil }
        let highest = sorted.map(\.y).max() ?? sorted[bounce].y
        let groundBand = sorted[bounce].y
            + 0.1 * max(0, highest - sorted[bounce].y)

        // Contact: first abrupt velocity change after the bounce,
        // away from the ground band so a second bounce is not chosen.
        let span = max(
            1,
            sorted[sorted.count - 1].moment.frameIndex
                - sorted[0].moment.frameIndex + 1
        )
        let confidence = min(1, Double(sorted.count) / Double(span))
        // The contact is the strongest velocity break after the
        // bounce, not the first threshold crossing: sparse points
        // and high frame rates both make early crossings fire
        // before the racket actually touches the ball.
        var strongest: (index: Int, change: Double)?
        for index in (bounce + 1)..<sorted.count {
            // Compare velocity just before and just after this point
            // over a fixed time span, so the impact signature does
            // not shrink per-frame at high frame rates.
            var before = index
            while before - 1 > bounce,
                  sorted[index].moment.timestampSeconds
                    - sorted[before - 1].moment.timestampSeconds <= 0.02 {
                before -= 1
            }
            if before == index, index - 1 > bounce { before = index - 1 }
            var after = index
            while after + 1 < sorted.count,
                  sorted[after + 1].moment.timestampSeconds
                    - sorted[index].moment.timestampSeconds <= 0.02 {
                after += 1
            }
            if after == index, index + 1 < sorted.count { after = index + 1 }
            let change = hypot(
                velocities[after].x - velocities[before].x,
                velocities[after].y - velocities[before].y
            )
            if sorted[index].y > groundBand,
               change > (strongest?.change ?? 0) {
                strongest = (index, change)
            }
        }
        guard let strongest,
              strongest.change > impactFraction * peakSpeed
        else { return nil }
        // Refine to the last frame still on the incoming path.
        // Extrapolating the previous two points, the first frame
        // displaced by the racket has a residual clearly above the
        // typical step; the contact frame is the one before it.
        // The onset is used, not the largest residual: after the
        // hit the ball keeps diverging from the incoming path, so
        // the residual keeps growing and its peak sits late.
        var contactIndex = max(bounce + 1, strongest.index - 1)
        let stepSizes = (1..<sorted.count).map { index in
            hypot(
                sorted[index].x - sorted[index - 1].x,
                sorted[index].y - sorted[index - 1].y
            )
        }.sorted()
        let medianStep = stepSizes[stepSizes.count / 2]
        let centre = sorted[strongest.index].moment.timestampSeconds
        for index in max(bounce + 2, strongest.index - 12)..<sorted.count {
            if sorted[index].moment.timestampSeconds - centre > 0.05 {
                break
            }
            if centre - sorted[index].moment.timestampSeconds > 0.05 {
                continue
            }
            let predictedX = 2 * sorted[index - 1].x - sorted[index - 2].x
            let predictedY = 2 * sorted[index - 1].y - sorted[index - 2].y
            let residual = hypot(
                sorted[index].x - predictedX,
                sorted[index].y - predictedY
            )
            if residual > 1.5 * medianStep {
                contactIndex = max(bounce + 1, index - 1)
                break
            }
        }
        return RacketContactResult(
            bounce: sorted[bounce].moment,
            contact: sorted[contactIndex].moment,
            confidence: confidence
        )
    }

    /// A real ball's position is continuous. A point whose entry
    /// and exit speeds are both several times the median step speed
    /// jumped away and back: a wrong-object detection, removed
    /// before it can move the bounce or invent a contact. Genuine
    /// bounce/contact points change direction but stay continuous,
    /// so their speeds remain in the same order of magnitude.
    static func removingOutliers(
        _ points: [BallPoint]
    ) -> [BallPoint] {
        guard points.count > 4 else { return points }
        var stepSpeeds: [Double] = []
        for index in 1..<points.count {
            let dt = points[index].moment.timestampSeconds
                - points[index - 1].moment.timestampSeconds
            guard dt > 0 else { stepSpeeds.append(0); continue }
            stepSpeeds.append(
                hypot(
                    points[index].x - points[index - 1].x,
                    points[index].y - points[index - 1].y
                ) / dt
            )
        }
        let median = stepSpeeds.sorted()[stepSpeeds.count / 2]
        guard median > 0 else { return points }
        return points.enumerated().compactMap { index, point in
            guard index > 0, index < points.count - 1 else { return point }
            let isOutlier = stepSpeeds[index - 1] > 4 * median
                && stepSpeeds[index] > 4 * median
            return isOutlier ? nil : point
        }
    }

    private func velocities(
        of points: [BallPoint]
    ) -> [(x: Double, y: Double)] {
        let half = velocityWindow / 2
        return points.indices.map { index in
            var upper = index
            while upper + 1 < points.count,
                  points[upper + 1].moment.timestampSeconds
                      - points[index].moment.timestampSeconds <= half {
                upper += 1
            }
            var lower = index
            while lower - 1 >= 0,
                  points[index].moment.timestampSeconds
                      - points[lower - 1].moment.timestampSeconds <= half {
                lower -= 1
            }
            if upper == index, index + 1 < points.count { upper = index + 1 }
            if lower == index, index - 1 >= 0 { lower = index - 1 }
            let dt = points[upper].moment.timestampSeconds
                - points[lower].moment.timestampSeconds
            guard dt > 0 else { return (0, 0) }
            return (
                (points[upper].x - points[lower].x) / dt,
                (points[upper].y - points[lower].y) / dt
            )
        }
    }
}
