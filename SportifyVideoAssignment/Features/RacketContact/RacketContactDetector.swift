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
        let sorted = points.sorted { $0.moment.frameIndex < $1.moment.frameIndex }
        guard sorted.count >= 8 else { return nil }
        let velocities = velocities(of: sorted)
        let speeds = velocities.map { ($0.x * $0.x + $0.y * $0.y).squareRoot() }
        guard let peakSpeed = speeds.max(), peakSpeed > 0 else { return nil }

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
            let neighbourhood = sorted.filter {
                abs($0.moment.timestampSeconds - centre) <= 0.1
            }
            if sorted[index].y <= (neighbourhood.map(\.y).min() ?? 0)
                    + 0.05 * heightRange {
                bounceIndex = index
                break
            }
        }
        guard let bounce = bounceIndex else { return nil }
        let highest = sorted.map(\.y).max() ?? sorted[bounce].y
        let groundBand = sorted[bounce].y
            + 0.1 * max(0, highest - sorted[bounce].y)

        // Contact: first abrupt velocity change after the bounce,
        // away from the ground band so a second bounce is not chosen.
        for index in (bounce + 1)..<sorted.count {
            let changeX = velocities[index].x - velocities[index - 1].x
            let changeY = velocities[index].y - velocities[index - 1].y
            let change = (changeX * changeX + changeY * changeY).squareRoot()
            if change > impactFraction * peakSpeed,
               sorted[index].y > groundBand {
                // The contact frame is the last frame on the incoming
                // parabola, before the velocity break is observed.
                let contact = max(bounce + 1, index - 1)
                let coverage = Double(sorted.count)
                    / Double(max(1, sorted.last!.moment.frameIndex
                        - sorted.first!.moment.frameIndex + 1))
                return RacketContactResult(
                    bounce: sorted[bounce].moment,
                    contact: sorted[contact].moment,
                    confidence: min(1, coverage)
                )
            }
        }
        return nil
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
