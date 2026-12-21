import XCTest
@testable import SportifyVideoAssignment

final class TakeoffLandingDetectorTests: XCTestCase {
    private let detector = TakeoffLandingDetector()

    /// Builds a synthetic skipping signal: contact phases at `baseline`,
    /// airborne phases following a parabola up to `peak`.
    /// Returns the samples plus the exact takeoff/landing frame indices.
    private func skippingSignal(
        framesPerSecond: Double,
        jumps: Int,
        contactDuration: Double = 0.15,
        airborneDuration: Double = 0.30,
        baseline: Double = 0.10,
        peak: Double = 0.19,
        noise: Double = 0
    ) -> (samples: [FootHeightSample], takeoffs: [Int], landings: [Int]) {
        var samples: [FootHeightSample] = []
        var takeoffs: [Int] = []
        var landings: [Int] = []
        var frame = 0
        var seed: UInt64 = 42

        func nextNoise() -> Double {
            // Deterministic pseudo-random noise in [-noise, noise].
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let unit = Double((seed >> 33) % 1000) / 1000.0
            return (unit * 2 - 1) * noise
        }

        func append(height: Double) {
            samples.append(FootHeightSample(
                moment: FrameMoment(
                    frameIndex: frame,
                    timestampSeconds: Double(frame) / framesPerSecond
                ),
                lowestAnkleY: height + nextNoise()
            ))
            frame += 1
        }

        let contactFrames = max(1, Int((contactDuration * framesPerSecond).rounded()))
        let airborneFrames = max(1, Int((airborneDuration * framesPerSecond).rounded()))

        for _ in 0..<jumps {
            for _ in 0..<contactFrames { append(height: baseline) }
            takeoffs.append(frame - 1)
            for step in 1...airborneFrames {
                let phase = Double(step) / Double(airborneFrames + 1)
                let height = baseline + (peak - baseline) * 4 * phase * (1 - phase)
                append(height: height)
            }
            landings.append(frame)
            // The landing frame itself is the first contact frame of the
            // next contact phase, appended by the next loop iteration.
        }
        for _ in 0..<contactFrames { append(height: baseline) }

        return (samples, takeoffs, landings)
    }

    func testDetectsEveryJumpAt30fps() {
        let signal = skippingSignal(framesPerSecond: 30, jumps: 4)
        let events = detector.detect(samples: signal.samples)

        let takeoffs = events.filter { $0.kind == .takeoff }.map(\.moment.frameIndex)
        let landings = events.filter { $0.kind == .landing }.map(\.moment.frameIndex)
        XCTAssertEqual(takeoffs.count, 4)
        XCTAssertEqual(landings.count, 4)
        for (detected, expected) in zip(takeoffs, signal.takeoffs) {
            XCTAssertLessThanOrEqual(abs(detected - expected), 1)
        }
        for (detected, expected) in zip(landings, signal.landings) {
            XCTAssertLessThanOrEqual(abs(detected - expected), 1)
        }
    }

    func testSameEventsAt60And240fps() {
        for fps in [60.0, 240.0] {
            let signal = skippingSignal(framesPerSecond: fps, jumps: 3)
            let events = detector.detect(samples: signal.samples)
            let takeoffs = events.filter { $0.kind == .takeoff }
            let landings = events.filter { $0.kind == .landing }
            XCTAssertEqual(takeoffs.count, 3, "fps \(fps)")
            XCTAssertEqual(landings.count, 3, "fps \(fps)")
            // Event timestamps agree across frame rates within one 30fps frame.
            for (event, expectedFrame) in zip(takeoffs, signal.takeoffs) {
                XCTAssertEqual(
                    event.moment.timestampSeconds,
                    Double(expectedFrame) / fps,
                    accuracy: 1.0 / 30.0,
                    "fps \(fps)"
                )
            }
        }
    }

    func testToleratesJointNoise() {
        let signal = skippingSignal(framesPerSecond: 30, jumps: 4, noise: 0.002)
        let events = detector.detect(samples: signal.samples)
        XCTAssertEqual(events.filter { $0.kind == .takeoff }.count, 4)
        XCTAssertEqual(events.filter { $0.kind == .landing }.count, 4)
    }

    func testDifferentCameraDistanceAndBaseline() {
        // Subject farther away: smaller heights, baseline higher in frame.
        let signal = skippingSignal(
            framesPerSecond: 30, jumps: 3, baseline: 0.35, peak: 0.40
        )
        let events = detector.detect(samples: signal.samples)
        XCTAssertEqual(events.filter { $0.kind == .takeoff }.count, 3)
        XCTAssertEqual(events.filter { $0.kind == .landing }.count, 3)
    }

    func testNoJumpProducesNoEvents() {
        let samples = (0..<90).map { frame in
            FootHeightSample(
                moment: FrameMoment(frameIndex: frame, timestampSeconds: Double(frame) / 30),
                lowestAnkleY: 0.10
            )
        }
        XCTAssertTrue(detector.detect(samples: samples).isEmpty)
    }

    func testMissingSamplesDoNotBreakDetection() {
        let signal = skippingSignal(framesPerSecond: 60, jumps: 3)
        // Drop every fifth sample, as Vision might on occluded frames.
        let sparse = signal.samples.enumerated()
            .filter { $0.offset % 5 != 4 }
            .map(\.element)
        let events = detector.detect(samples: sparse)
        XCTAssertEqual(events.filter { $0.kind == .takeoff }.count, 3)
        XCTAssertEqual(events.filter { $0.kind == .landing }.count, 3)
    }

    func testEventsAlternateAndAreOrdered() {
        let signal = skippingSignal(framesPerSecond: 30, jumps: 5)
        let events = detector.detect(samples: signal.samples)
        for (previous, next) in zip(events, events.dropFirst()) {
            XCTAssertNotEqual(previous.kind, next.kind)
            XCTAssertLessThan(previous.moment.frameIndex, next.moment.frameIndex)
        }
    }
}
