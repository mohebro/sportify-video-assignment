import Foundation

/// One frame's foot signal: the normalised height of the lower ankle.
///
/// Vision reports normalised coordinates with the origin at the bottom-left,
/// so a larger `lowestAnkleY` means the foot is higher above the ground.
/// The lower of the two ankles is used because takeoff is defined by the
/// *last* foot leaving the ground and landing by the *first* foot touching
/// it; both are governed by whichever foot is lowest.
struct FootHeightSample: Equatable {
    let moment: FrameMoment
    let lowestAnkleY: Double
}

enum FootContactEventKind: String, Equatable {
    case takeoff
    case landing
}

struct FootContactEvent: Equatable, Identifiable {
    let kind: FootContactEventKind
    let moment: FrameMoment

    var id: String { "\(kind.rawValue)-\(moment.frameIndex)" }
}

/// Detects takeoff and landing frames from an ankle-height signal.
///
/// The detector is deliberately independent of Vision, AVFoundation and any
/// particular video: it consumes normalised samples and calibrates itself
/// per video, so the same code works at any frame rate, resolution or
/// camera distance. All durations are in seconds, never frame counts.
///
/// Method:
/// 1. Estimate the contact baseline from a low percentile of ankle heights
///    (the feet spend part of every skip on the ground) and the jump range
///    from a high percentile. Thresholds are fractions of that range.
/// 2. Smooth the signal over a short time window to suppress joint jitter.
/// 3. Find sustained airborne runs above the high threshold (hysteresis),
///    merging runs separated by implausibly short contact and discarding
///    runs too short to be a real jump.
/// 4. For each airborne run, takeoff is the last frame at or below the low
///    threshold before it, and landing is the first such frame after it —
///    matching the assignment's definitions of last/first contact frame.
struct TakeoffLandingDetector {
    /// Shortest airborne phase accepted as a jump, in seconds.
    var minimumAirborneDuration = 0.06
    /// Contact phases shorter than this merge neighbouring airborne runs.
    var minimumContactDuration = 0.04
    /// Smoothing window in seconds; kept short so event frames stay sharp.
    var smoothingWindow = 0.03
    /// A gap in samples longer than this splits the signal into segments.
    var maximumSampleGap = 0.15

    func detect(samples: [FootHeightSample]) -> [FootContactEvent] {
        let sorted = samples.sorted { $0.moment.frameIndex < $1.moment.frameIndex }
        guard sorted.count >= 5 else { return [] }

        var events: [FootContactEvent] = []
        for segment in segments(of: sorted) {
            events.append(contentsOf: detect(in: segment))
        }
        return events
    }

    // MARK: - Segments

    private func segments(of samples: [FootHeightSample]) -> [[FootHeightSample]] {
        var result: [[FootHeightSample]] = []
        var current: [FootHeightSample] = []
        for sample in samples {
            if let last = current.last,
               sample.moment.timestampSeconds - last.moment.timestampSeconds > maximumSampleGap {
                result.append(current)
                current = []
            }
            current.append(sample)
        }
        if !current.isEmpty { result.append(current) }
        return result.filter { $0.count >= 5 }
    }

    // MARK: - Detection in one segment

    private func detect(in samples: [FootHeightSample]) -> [FootContactEvent] {
        let heights = samples.map(\.lowestAnkleY)
        let baseline = percentile(heights, 0.10)
        let peak = percentile(heights, 0.95)
        let range = peak - baseline
        // No meaningful vertical travel: the subject never leaves the ground.
        guard range > 0.01 else { return [] }

        let lowThreshold = baseline + max(0.08 * range, 0.004)
        let highThreshold = baseline + max(0.35 * range, 0.012)
        let smoothed = smoothedHeights(samples)

        let runs = airborneRuns(samples: samples, heights: smoothed, above: highThreshold)
        var events: [FootContactEvent] = []
        for run in runs {
            if let takeoff = lastContactIndex(
                in: smoothed, before: run.lowerBound, atOrBelow: lowThreshold
            ) {
                events.append(FootContactEvent(kind: .takeoff, moment: samples[takeoff].moment))
            }
            if let landing = firstContactIndex(
                in: smoothed, from: run.upperBound, atOrBelow: lowThreshold
            ) {
                events.append(FootContactEvent(kind: .landing, moment: samples[landing].moment))
            }
        }
        return deduplicated(events)
    }

    /// Index ranges (lower..<upper) of sustained airborne phases.
    private func airborneRuns(
        samples: [FootHeightSample],
        heights: [Double],
        above threshold: Double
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

        // Merge runs separated by a contact phase too short to be real
        // (a single noisy frame dipping below the threshold mid-jump).
        var merged: [Range<Int>] = []
        for run in raw {
            if let last = merged.last,
               samples[run.lowerBound].moment.timestampSeconds
                   - samples[last.upperBound - 1].moment.timestampSeconds
                   < minimumContactDuration {
                merged[merged.count - 1] = last.lowerBound..<run.upperBound
            } else {
                merged.append(run)
            }
        }

        // Discard runs too short to be a jump (joint jitter spikes).
        return merged.filter { run in
            let duration = samples[run.upperBound - 1].moment.timestampSeconds
                - samples[run.lowerBound].moment.timestampSeconds
            return duration >= minimumAirborneDuration || run.count >= 3
        }
    }

    private func lastContactIndex(
        in heights: [Double], before index: Int, atOrBelow threshold: Double
    ) -> Int? {
        var candidate = index - 1
        while candidate >= 0 {
            if heights[candidate] <= threshold { return candidate }
            candidate -= 1
        }
        return nil
    }

    private func firstContactIndex(
        in heights: [Double], from index: Int, atOrBelow threshold: Double
    ) -> Int? {
        var candidate = index
        while candidate < heights.count {
            if heights[candidate] <= threshold { return candidate }
            candidate += 1
        }
        return nil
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

    private func smoothedHeights(_ samples: [FootHeightSample]) -> [Double] {
        let radius = smoothingWindow / 2
        return samples.indices.map { index in
            let centre = samples[index].moment.timestampSeconds
            var sum = 0.0
            var count = 0
            var neighbour = index
            while neighbour >= 0,
                  centre - samples[neighbour].moment.timestampSeconds <= radius {
                sum += samples[neighbour].lowestAnkleY
                count += 1
                neighbour -= 1
            }
            neighbour = index + 1
            while neighbour < samples.count,
                  samples[neighbour].moment.timestampSeconds - centre <= radius {
                sum += samples[neighbour].lowestAnkleY
                count += 1
                neighbour += 1
            }
            return sum / Double(count)
        }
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
