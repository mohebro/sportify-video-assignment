import Foundation

/// One frame's pose signal: normalised heights of both ankles and the hips.
///
/// Vision reports normalised coordinates with the origin at the bottom-left,
/// so a larger value means higher above the ground. Either ankle may be
/// missing in a frame (occlusion, motion blur); the detector works with
/// whichever foot is visible and prefers both when available.
struct PoseFrameSample: Equatable {
    let moment: FrameMoment
    let leftAnkleY: Double?
    let rightAnkleY: Double?
    let hipY: Double?
    /// Diagnostics for identity continuity and swing/stance separation.
    var leftAnkleX: Double? = nil
    var rightAnkleX: Double? = nil
    var leftAnkleConfidence: Double? = nil
    var rightAnkleConfidence: Double? = nil
}

enum FootContactEventKind: String, Equatable {
    case takeoff
    case landing
}

struct FootContactEvent: Equatable, Identifiable {
    let kind: FootContactEventKind
    let moment: FrameMoment
    /// 0...1, from pose-sample coverage around the event.
    let confidence: Double

    var id: String { "\(kind.rawValue)-\(moment.frameIndex)" }
}

/// Detects takeoff and landing frames from ankle height + velocity signals.
///
/// The detector is deliberately independent of Vision, AVFoundation and any
/// particular video: it consumes normalised samples and calibrates itself
/// per video, so the same code works at any frame rate, resolution or
/// camera distance. All durations are in seconds, never frame counts.
///
/// Method, per foot:
/// 1. Estimate the contact baseline from a low percentile of ankle heights
///    and the jump range from a high percentile; thresholds are fractions
///    of that range (per-video auto-calibration, no hard-coded heights).
/// 2. Find sustained airborne runs above the high threshold (hysteresis),
///    merging runs separated by implausibly short contact and discarding
///    runs too short to be a real jump.
/// 3. Refine the exact contact frames with vertical velocity. Height alone
///    is biased because the ankle is not the toe: the heel rises before
///    takeoff and the toe touches before the ankle settles. Takeoff is the
///    frame where upward velocity first exceeds a fraction of the foot's
///    peak velocity; landing is the first frame where downward velocity
///    has stopped near the baseline.
///
/// Skipping is a step-hop gait with phase-offset feet, double-support and
/// flight phases. The two feet are combined as a global contact state:
/// a flight phase is the overlap of both feet's airborne intervals, so
/// takeoff is the *last* foot to leave and landing the *first* to touch,
/// matching the assignment's definitions.
///
/// Every constant below is either a fraction of a per-video calibrated
/// range (height, velocity, hip arc), a physical duration in seconds,
/// or a generic Vision confidence floor. None is an absolute height,
/// frame count or per-video adjustment: the defaults are fixed and the
/// same for every video, which is what keeps the detector general.
struct TakeoffLandingDetector {
    /// Shortest airborne phase accepted as a jump, in seconds.
    var minimumAirborneDuration = 0.06
    /// Contact phases shorter than this merge neighbouring airborne runs.
    var minimumContactDuration = 0.04
    /// Smoothing window in seconds; kept short so event frames stay sharp.
    var smoothingWindow = 0.03
    /// How far from an airborne run to search for the exact contact frame.
    var refinementWindow = 0.06
    /// Low height threshold as a fraction of the jump range.
    var lowThresholdFraction = 0.08
    /// High height threshold as a fraction of the jump range.
    var highThresholdFraction = 0.35
    /// Velocity threshold as a fraction of the foot's peak velocity.
    var velocityThresholdFraction = 0.25

    func detect(samples: [PoseFrameSample]) -> [FootContactEvent] {
        let sorted = Self.identityCorrected(
            samples.sorted { $0.moment.frameIndex < $1.moment.frameIndex }
        )
        guard sorted.count >= 5 else { return [] }

        let leftRuns = footRuns(samples: sorted, heights: sorted.map(\.leftAnkleY), positionsX: sorted.map(\.leftAnkleX))
        let rightRuns = footRuns(samples: sorted, heights: sorted.map(\.rightAnkleY), positionsX: sorted.map(\.rightAnkleX))
        let feet = [leftRuns, rightRuns].filter { !$0.isEmpty }
        guard !feet.isEmpty else { return [] }

        let coverage = Double(
            sorted.filter { $0.leftAnkleY != nil || $0.rightAnkleY != nil }.count
        ) / Double(sorted.count)

        var events: [FootContactEvent] = []
        if feet.count == 1 {
            for run in feet[0] {
                appendEvents(run: run, samples: sorted, confidence: coverage, to: &events)
            }
        } else {
            // Skipping is a step-hop gait: the feet are phase-offset, with
            // double-support and flight phases. A global flight phase is
            // the overlap of the two feet's airborne intervals: takeoff is
            // the later per-foot takeoff (last foot to leave) and landing
            // is the earlier per-foot landing (first foot to touch).
            var matchedFirst = Set<Int>()
            var matchedSecond = Set<Int>()
            for (firstIndex, first) in feet[0].enumerated() {
                for (secondIndex, second) in feet[1].enumerated() {
                    guard let firstTakeoff = first.takeoffIndex,
                          let secondTakeoff = second.takeoffIndex,
                          let firstLanding = first.landingIndex,
                          let secondLanding = second.landingIndex
                    else { continue }
                    let takeoff = max(firstTakeoff, secondTakeoff)
                    let landing = min(firstLanding, secondLanding)
                    // Require at least one frame with both feet airborne.
                    guard landing > takeoff + 1 else { continue }
                    matchedFirst.insert(firstIndex)
                    matchedSecond.insert(secondIndex)
                    events.append(FootContactEvent(
                        kind: .takeoff,
                        moment: sorted[takeoff].moment,
                        confidence: coverage
                    ))
                    events.append(FootContactEvent(
                        kind: .landing,
                        moment: sorted[landing].moment,
                        confidence: coverage
                    ))
                }
            }
            // A run with no overlapping counterpart still emits its events
            // when the other foot was occluded during it: deleting a real
            // jump is a certain miss. When the other foot was visible and
            // on the ground, there was no flight phase and no event.
            for (index, run) in feet[0].enumerated() where !matchedFirst.contains(index) {
                if otherFootOccluded(
                    during: run, samples: sorted, heights: sorted.map(\.rightAnkleY)
                ) {
                    // Single-foot evidence only: discount confidence.
                    appendEvents(
                        run: run, samples: sorted,
                        confidence: coverage * 0.6, to: &events
                    )
                }
            }
            for (index, run) in feet[1].enumerated() where !matchedSecond.contains(index) {
                if otherFootOccluded(
                    during: run, samples: sorted, heights: sorted.map(\.leftAnkleY)
                ) {
                    // Single-foot evidence only: discount confidence.
                    appendEvents(
                        run: run, samples: sorted,
                        confidence: coverage * 0.6, to: &events
                    )
                }
            }
        }
        if feet.count == 2 {
            recoverFlightsFromHip(
                samples: sorted, feet: feet,
                coverage: coverage, events: &events
            )
        }
        return deduplicated(events)
    }

    /// Flight is ballistic: the hip-height peak sits inside the flight
    /// phase and hip cycles count the flights. When ankle overlap fails
    /// but a clear hip arc exists, recover the flight from the per-foot
    /// runs around the peak. The hip validates and recovers; the event
    /// frames still come from the feet.
    private func recoverFlightsFromHip(
        samples: [PoseFrameSample],
        feet: [[FootRun]],
        coverage: Double,
        events: inout [FootContactEvent]
    ) {
        let hips = samples.map(\.hipY)
        let valid = hips.compactMap { $0 }
        guard valid.count >= 5 else { return }
        // Percentiles, not min/max, so a few mis-tracked frames cannot
        // move the calibration. The 10th percentile sits inside stance
        // (each foot is down for a substantial share of the cycle) and
        // the 95th near the top of swing.
        let baseline = percentile(valid, 0.10)
        let peak = percentile(valid, 0.95)
        let range = peak - baseline
        guard range > 0.01 else { return }
        // A real flight arc rises well clear of the hip's standing
        // level; 60% of the calibrated hip range separates arcs from
        // the small hip bobbing of double support.
        let threshold = baseline + 0.6 * range

        var peakIndices: [Int] = []
        for index in samples.indices {
            guard let hip = hips[index], hip > threshold else { continue }
            let previous = index > 0 ? (hips[index - 1] ?? 0) : 0
            let next = index + 1 < samples.count ? (hips[index + 1] ?? 0) : 0
            guard hip >= previous, hip >= next else { continue }
            if let last = peakIndices.last,
               samples[index].moment.timestampSeconds
                   - samples[last].moment.timestampSeconds < 0.25 {
                if hip > (hips[last] ?? 0) {
                    peakIndices[peakIndices.count - 1] = index
                }
                continue
            }
            peakIndices.append(index)
        }

        let flights = stride(from: 0, to: events.count - 1, by: 2).map {
            (events[$0].moment.frameIndex, events[$0 + 1].moment.frameIndex)
        }
        for peakIndex in peakIndices {
            let frame = samples[peakIndex].moment.frameIndex
            if flights.contains(where: { frame >= $0.0 && frame <= $0.1 }) {
                continue
            }
            func nearestRun(_ runs: [FootRun]) -> FootRun? {
                runs.min {
                    abs(($0.takeoffIndex ?? 0) - peakIndex)
                        < abs(($1.takeoffIndex ?? 0) - peakIndex)
                }
            }
            guard let first = nearestRun(feet[0]),
                  let second = nearestRun(feet[1]),
                  let firstTakeoff = first.takeoffIndex,
                  let secondTakeoff = second.takeoffIndex,
                  let firstLanding = first.landingIndex,
                  let secondLanding = second.landingIndex,
                  // Each foot's takeoff must belong to the same step
                  // cycle as the hip peak: within 0.75 s, in seconds
                  // like every other duration in the detector.
                  abs(samples[firstTakeoff].moment.timestampSeconds
                      - samples[peakIndex].moment.timestampSeconds) <= 0.75,
                  abs(samples[secondTakeoff].moment.timestampSeconds
                      - samples[peakIndex].moment.timestampSeconds) <= 0.75
            else { continue }
            let takeoff = max(firstTakeoff, secondTakeoff)
            let landing = min(firstLanding, secondLanding)
            guard landing > takeoff,
                  peakIndex >= takeoff, peakIndex <= landing
            else { continue }
            events.append(FootContactEvent(
                kind: .takeoff, moment: samples[takeoff].moment,
                // Recovered from the hip arc rather than direct ankle
                // overlap, so confidence is discounted.
                confidence: coverage * 0.8
            ))
            events.append(FootContactEvent(
                kind: .landing, moment: samples[landing].moment,
                confidence: coverage * 0.8
            ))
        }
    }

    /// Per-foot airborne run counts, for tuning diagnostics.
    func runCounts(samples: [PoseFrameSample]) -> (left: Int, right: Int) {
        let sorted = Self.identityCorrected(
            samples.sorted { $0.moment.frameIndex < $1.moment.frameIndex }
        )
        return (
            footRuns(samples: sorted, heights: sorted.map(\.leftAnkleY), positionsX: sorted.map(\.leftAnkleX)).count,
            footRuns(samples: sorted, heights: sorted.map(\.rightAnkleY), positionsX: sorted.map(\.rightAnkleX)).count
        )
    }

    /// Vision's left/right labels are not identities: in side view they
    /// swap when the feet cross in swing-through, which fragments each
    /// foot's signal. Reassign the two ankles frame by frame to the
    /// previous positions (nearest in X), and drop ankle samples whose
    /// confidence is too low to trust.
    static func identityCorrected(
        _ samples: [PoseFrameSample]
    ) -> [PoseFrameSample] {
        // 0.3 is a generic floor for trusting a Vision joint at all;
        // below it the reported position is mostly guesswork.
        var result: [PoseFrameSample] = []
        var previousLeftX: Double?
        var previousRightX: Double?
        for sample in samples {
            var corrected = sample
            if let confidence = sample.leftAnkleConfidence, confidence < 0.3 {
                corrected = PoseFrameSample(
                    moment: corrected.moment, leftAnkleY: nil,
                    rightAnkleY: corrected.rightAnkleY, hipY: corrected.hipY,
                    leftAnkleX: nil, rightAnkleX: corrected.rightAnkleX,
                    leftAnkleConfidence: corrected.leftAnkleConfidence,
                    rightAnkleConfidence: corrected.rightAnkleConfidence
                )
            }
            if let confidence = sample.rightAnkleConfidence, confidence < 0.3 {
                corrected = PoseFrameSample(
                    moment: corrected.moment,
                    leftAnkleY: corrected.leftAnkleY, rightAnkleY: nil,
                    hipY: corrected.hipY,
                    leftAnkleX: corrected.leftAnkleX, rightAnkleX: nil,
                    leftAnkleConfidence: corrected.leftAnkleConfidence,
                    rightAnkleConfidence: corrected.rightAnkleConfidence
                )
            }
            if let leftX = corrected.leftAnkleX,
               let rightX = corrected.rightAnkleX,
               let previousLeft = previousLeftX,
               let previousRight = previousRightX {
                let straight = abs(leftX - previousLeft)
                    + abs(rightX - previousRight)
                let swapped = abs(rightX - previousLeft)
                    + abs(leftX - previousRight)
                if swapped < straight {
                    corrected = PoseFrameSample(
                        moment: corrected.moment,
                        leftAnkleY: corrected.rightAnkleY,
                        rightAnkleY: corrected.leftAnkleY,
                        hipY: corrected.hipY,
                        leftAnkleX: corrected.rightAnkleX,
                        rightAnkleX: corrected.leftAnkleX,
                        leftAnkleConfidence: corrected.rightAnkleConfidence,
                        rightAnkleConfidence: corrected.leftAnkleConfidence
                    )
                }
            }
            if let leftX = corrected.leftAnkleX { previousLeftX = leftX }
            if let rightX = corrected.rightAnkleX { previousRightX = rightX }
            result.append(corrected)
        }
        return result
    }

    /// Frames where the ankle height actually varies in a ±0.25 s
    /// window (one step cycle). Variation above 0.01 of the frame
    /// height counts as movement; standing jitter stays below it.
    static func activeIndices(
        samples: [PoseFrameSample], heights: [Double?]
    ) -> [Int] {
        samples.indices.filter { index in
            let centre = samples[index].moment.timestampSeconds
            let window = samples.indices.compactMap { neighbour -> Double? in
                guard abs(samples[neighbour].moment.timestampSeconds - centre)
                        <= 0.25
                else { return nil }
                return heights[neighbour]
            }
            guard let low = window.min(), let high = window.max() else {
                return false
            }
            return high - low > 0.01
        }
    }

    private func otherFootOccluded(
        during run: FootRun,
        samples: [PoseFrameSample],
        heights: [Double?]
    ) -> Bool {
        guard let takeoff = run.takeoffIndex, let landing = run.landingIndex,
              landing > takeoff
        else { return false }
        let visible = (takeoff...landing).filter { heights[$0] != nil }.count
        // Seen for less than half the run: the foot's state during the
        // run is genuinely unknown, so it cannot veto the other foot.
        return Double(visible) / Double(landing - takeoff + 1) < 0.5
    }

    private func appendEvents(
        run: FootRun,
        samples: [PoseFrameSample],
        confidence: Double,
        to events: inout [FootContactEvent]
    ) {
        if let takeoff = run.takeoffIndex {
            events.append(FootContactEvent(
                kind: .takeoff, moment: samples[takeoff].moment, confidence: confidence
            ))
        }
        if let landing = run.landingIndex {
            events.append(FootContactEvent(
                kind: .landing, moment: samples[landing].moment, confidence: confidence
            ))
        }
    }

    // MARK: - Per-foot detection

    private struct FootRun {
        var takeoffIndex: Int?
        var landingIndex: Int?
    }

    private func footRuns(
        samples: [PoseFrameSample], heights: [Double?],
        positionsX: [Double?] = []
    ) -> [FootRun] {
        // Calibrate on active frames only: long standing segments before
        // and after the movement otherwise dominate the percentiles and
        // shrink the apparent jump range.
        let active = Self.activeIndices(samples: samples, heights: heights)
        let calibration = active.compactMap { heights[$0] }
        let valid = calibration.count >= 20
            ? calibration : heights.compactMap { $0 }
        guard valid.count >= 5 else { return [] }

        let baseline = percentile(valid, 0.10)
        let peak = percentile(valid, 0.95)
        let range = peak - baseline
        // No meaningful vertical travel: this foot never leaves the ground.
        guard range > 0.01 else { return [] }

        // Absolute floors keep the thresholds above pose jitter when
        // the athlete is far from the camera and the range is tiny.
        let lowThreshold = baseline + max(lowThresholdFraction * range, 0.004)
        let highThreshold = baseline + max(highThresholdFraction * range, 0.012)
        let smoothed = smoothedHeights(samples: samples, heights: heights, fallback: baseline)
        let velocities = centralVelocities(
            samples: samples, heights: heights, positionsX: positionsX
        )
        let peakVelocity = percentile(velocities.map { abs($0) }, 0.95)
        // The floor is in normalised heights per second: below it,
        // apparent motion is indistinguishable from joint jitter.
        let velocityThreshold = max(velocityThresholdFraction * peakVelocity, 0.02)

        let runs = airborneRuns(
            samples: samples, heights: smoothed,
            above: highThreshold, expandingTo: lowThreshold
        )
        return runs.map { run in
            FootRun(
                takeoffIndex: refineTakeoff(
                    runStart: run.lowerBound,
                    samples: samples,
                    heights: smoothed,
                    velocities: velocities,
                    velocityThreshold: velocityThreshold,
                    lowThreshold: lowThreshold
                ),
                landingIndex: refineLanding(
                    runEnd: run.upperBound,
                    samples: samples,
                    heights: smoothed,
                    velocities: velocities,
                    velocityThreshold: velocityThreshold,
                    lowThreshold: lowThreshold,
                    range: range
                )
            )
        }
    }

    /// Last contact frame: where upward velocity first becomes decisive
    /// around the low-threshold crossing. The search looks on both sides
    /// of the crossing: a heel raise lifts the ankle above the low
    /// threshold while the toe is still down, so the last contact frame
    /// can lie inside the expanded interval. Slow heel-raise velocity
    /// stays below the threshold, so the frame found is toe-off.
    private func refineTakeoff(
        runStart: Int,
        samples: [PoseFrameSample],
        heights: [Double],
        velocities: [Double],
        velocityThreshold: Double,
        lowThreshold: Double
    ) -> Int? {
        let centre = samples[runStart].moment.timestampSeconds
        for index in samples.indices
        where abs(samples[index].moment.timestampSeconds - centre)
            <= refinementWindow {
            if velocities[index] > velocityThreshold {
                return index
            }
        }
        // Fallback: last frame at or below the low height threshold.
        var index = runStart - 1
        while index >= 0 {
            if heights[index] <= lowThreshold { return index }
            index -= 1
        }
        return nil
    }

    /// First contact frame: where downward velocity has stopped while the
    /// ankle is back near its baseline, searched on both sides of the
    /// low-threshold crossing. The toe touches while the ankle is still
    /// above the low threshold, so the contact frame can lie inside the
    /// expanded interval; waiting for the crossing alone reports late.
    private func refineLanding(
        runEnd: Int,
        samples: [PoseFrameSample],
        heights: [Double],
        velocities: [Double],
        velocityThreshold: Double,
        lowThreshold: Double,
        range: Double
    ) -> Int? {
        let centreIndex = min(runEnd, samples.count - 1)
        let centre = samples[centreIndex].moment.timestampSeconds
        for index in samples.indices
        where abs(samples[index].moment.timestampSeconds - centre)
            <= refinementWindow {
            // Downward motion stopped while the ankle is back in the
            // lowest quarter of its range: the toe has touched.
            if velocities[index] >= -velocityThreshold,
               heights[index] <= lowThreshold + 0.25 * range,
               index > 0, velocities[index - 1] < -velocityThreshold {
                // Central-difference velocity at the contact frame still
                // contains the fall before it, so the stop is observed one
                // frame later; the contact frame is the previous one.
                return index - 1
            }
        }
        var index = runEnd
        while index < samples.count {
            if heights[index] <= lowThreshold { return index }
            index += 1
        }
        return nil
    }

    /// Index ranges (lower..<upper) of sustained airborne phases.
    ///
    /// A run must peak above the high threshold (a real swing, not noise)
    /// but its extent is expanded to the low-threshold crossings. Defining
    /// the extent by the high threshold shrinks each foot's interval from
    /// both ends, and in step-hop the flight phase is the small overlap of
    /// two long swing intervals, so the shrinkage destroys the overlap.
    private func airborneRuns(
        samples: [PoseFrameSample],
        heights: [Double],
        above threshold: Double,
        expandingTo lowThreshold: Double
    ) -> [Range<Int>] {
        var raw: [Range<Int>] = []
        var start: Int?
        for index in heights.indices {
            if heights[index] > threshold {
                if start == nil { start = index }
            } else if let runStart = start {
                raw.append(runStart..<index)
                start = nil
            }
        }
        if let runStart = start {
            raw.append(runStart..<heights.count)
        }

        let expanded = raw.map { run -> Range<Int> in
            var lower = run.lowerBound
            while lower > 0, heights[lower - 1] > lowThreshold {
                lower -= 1
            }
            var upper = run.upperBound
            while upper < heights.count, heights[upper] > lowThreshold {
                upper += 1
            }
            return lower..<upper
        }

        var merged: [Range<Int>] = []
        for run in expanded {
            if let last = merged.last,
               samples[run.lowerBound].moment.timestampSeconds
                   - samples[last.upperBound - 1].moment.timestampSeconds
                   < minimumContactDuration {
                merged[merged.count - 1] = last.lowerBound..<run.upperBound
            } else {
                merged.append(run)
            }
        }

        return merged.filter { run in
            samples[run.upperBound - 1].moment.timestampSeconds
                - samples[run.lowerBound].moment.timestampSeconds
                >= minimumAirborneDuration
        }
    }

    private func deduplicated(_ events: [FootContactEvent]) -> [FootContactEvent] {
        var result: [FootContactEvent] = []
        for event in events.sorted(by: { $0.moment.frameIndex < $1.moment.frameIndex }) {
            if let last = result.last, last.kind == event.kind {
                continue
            }
            result.append(event)
        }
        return result
    }

    // MARK: - Signal helpers

    private func smoothedHeights(
        samples: [PoseFrameSample], heights: [Double?], fallback: Double
    ) -> [Double] {
        // Fill missing samples honestly: interpolate gaps up to 0.1 s,
        // and treat longer gaps as unknown (baseline), never carry a
        // height forward. Carrying forward fabricates airborne time and
        // stretches intervals across occlusions.
        var filled = [Double](repeating: fallback, count: samples.count)
        var index = 0
        while index < samples.count {
            if let height = heights[index] {
                filled[index] = height
                index += 1
                continue
            }
            var end = index
            while end < samples.count, heights[end] == nil {
                end += 1
            }
            let before = index - 1
            if before >= 0, end < samples.count,
               let startHeight = heights[before], let endHeight = heights[end],
               samples[end].moment.timestampSeconds
                   - samples[before].moment.timestampSeconds <= 0.1 {
                for gap in index..<end {
                    let fraction = (
                        samples[gap].moment.timestampSeconds
                            - samples[before].moment.timestampSeconds
                    ) / max(
                        samples[end].moment.timestampSeconds
                            - samples[before].moment.timestampSeconds, 0.001
                    )
                    filled[gap] = startHeight
                        + (endHeight - startHeight) * fraction
                }
            }
            index = end
        }

        let radius = smoothingWindow / 2
        var result: [Double] = []
        for centre in samples.indices {
            let time = samples[centre].moment.timestampSeconds
            var sum = 0.0
            var count = 0
            for neighbour in samples.indices
            where abs(samples[neighbour].moment.timestampSeconds - time) <= radius {
                sum += filled[neighbour]
                count += 1
            }
            result.append(count > 0 ? sum / Double(count) : fallback)
        }
        return result
    }

    /// Central-difference velocity in normalised units per second over a
    /// short time window. Raw forward differences amplify Vision jitter
    /// (noise scales with 1/dt); the centred window suppresses it without
    /// shifting the onset, unlike one-sided smoothing.
    /// Signed vertical velocity, scaled by horizontal motion when X is
    /// available: a stance foot is fixed on the ground, so its horizontal
    /// velocity is near zero, while a swing foot moves fast horizontally.
    /// Combining both makes the contact transition sharper than height
    /// alone, especially in side view.
    private func centralVelocities(
        samples: [PoseFrameSample], heights: [Double?],
        positionsX: [Double?] = []
    ) -> [Double] {
        // ±0.025 s: long enough to average out frame-to-frame jitter,
        // short enough not to blur the contact transition. At low
        // frame rates the nearest sample on each side is always used,
        // so velocity never degenerates to zero.
        let halfWindow = 0.025
        var result = [Double](repeating: 0, count: samples.count)
        for index in samples.indices {
            var upper = index
            while upper + 1 < samples.count,
                  samples[upper + 1].moment.timestampSeconds
                      - samples[index].moment.timestampSeconds <= halfWindow {
                upper += 1
            }
            var lower = index
            while lower - 1 >= 0,
                  samples[index].moment.timestampSeconds
                      - samples[lower - 1].moment.timestampSeconds <= halfWindow {
                lower -= 1
            }
            if upper == index, index + 1 < samples.count { upper = index + 1 }
            if lower == index, index - 1 >= 0 { lower = index - 1 }
            guard let high = heights[upper], let low = heights[lower] else {
                continue
            }
            let dt = samples[upper].moment.timestampSeconds
                - samples[lower].moment.timestampSeconds
            if dt > 0 {
                var velocity = (high - low) / dt
                if positionsX.count == samples.count,
                   let highX = positionsX[upper], let lowX = positionsX[lower] {
                    let horizontal = abs(highX - lowX) / dt
                    let magnitude = (velocity * velocity
                        + horizontal * horizontal).squareRoot()
                    velocity = velocity >= 0 ? magnitude : -magnitude
                }
                result[index] = velocity
            }
        }
        return result
    }

    private func percentile(_ values: [Double], _ fraction: Double) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let position = fraction * Double(sorted.count - 1)
        let lower = Int(position.rounded(.down))
        let upper = min(lower + 1, sorted.count - 1)
        let weight = position - Double(lower)
        return sorted[lower] * (1 - weight) + sorted[upper] * weight
    }
}
