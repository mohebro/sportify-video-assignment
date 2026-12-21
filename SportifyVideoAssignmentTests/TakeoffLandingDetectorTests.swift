import Foundation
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
        noise: Double = 0,
        heelRaiseFrames: Int = 0
    ) -> (samples: [PoseFrameSample], takeoffs: [Int], landings: [Int]) {
        var samples: [PoseFrameSample] = []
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
            samples.append(PoseFrameSample(
                moment: FrameMoment(
                    frameIndex: frame,
                    timestampSeconds: Double(frame) / framesPerSecond
                ),
                leftAnkleY: height + nextNoise(),
                rightAnkleY: height + 0.005 + nextNoise(),
                hipY: height + 0.35
            ))
            frame += 1
        }

        let contactFrames = max(1, Int((contactDuration * framesPerSecond).rounded()))
        let airborneFrames = max(1, Int((airborneDuration * framesPerSecond).rounded()))

        for _ in 0..<jumps {
            for step in 0..<contactFrames {
                // Heel raises before toe-off: the ankle rises slowly while
                // the toe is still on the ground.
                var height = baseline
                if heelRaiseFrames > 0, step >= contactFrames - heelRaiseFrames {
                    height += 0.012 * Double(step - (contactFrames - heelRaiseFrames) + 1)
                        / Double(heelRaiseFrames)
                }
                append(height: height)
            }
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
        XCTAssertEqual(takeoffs, signal.takeoffs)
        XCTAssertEqual(landings, signal.landings)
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
            PoseFrameSample(
                moment: FrameMoment(frameIndex: frame, timestampSeconds: Double(frame) / 30),
                leftAnkleY: 0.10,
                rightAnkleY: 0.105,
                hipY: 0.45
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

extension TakeoffLandingDetectorTests {
    func testHeelRaiseDoesNotMoveTakeoffEarlier() {
        let signal = skippingSignal(framesPerSecond: 30, jumps: 3, heelRaiseFrames: 2)
        let events = detector.detect(samples: signal.samples)
        XCTAssertEqual(
            events.filter { $0.kind == .takeoff }.map(\.moment.frameIndex),
            signal.takeoffs
        )
        XCTAssertEqual(
            events.filter { $0.kind == .landing }.map(\.moment.frameIndex),
            signal.landings
        )
    }

    func testSingleVisibleFootStillDetects() {
        let signal = skippingSignal(framesPerSecond: 30, jumps: 3)
        let oneFoot = signal.samples.map { sample in
            PoseFrameSample(
                moment: sample.moment,
                leftAnkleY: sample.leftAnkleY,
                rightAnkleY: nil,
                hipY: sample.hipY
            )
        }
        let events = detector.detect(samples: oneFoot)
        XCTAssertEqual(events.filter { $0.kind == .takeoff }.count, 3)
        XCTAssertEqual(events.filter { $0.kind == .landing }.count, 3)
    }
}

extension TakeoffLandingDetectorTests {
    func testOccludedFootRunStillEmitsEvents() {
        let signal = skippingSignal(framesPerSecond: 30, jumps: 3)
        // Hide the right foot for the whole second jump.
        let occluded = signal.samples.map { sample -> PoseFrameSample in
            let frame = sample.moment.frameIndex
            let hidden = frame >= signal.takeoffs[1] && frame <= signal.landings[1]
            return PoseFrameSample(
                moment: sample.moment,
                leftAnkleY: sample.leftAnkleY,
                rightAnkleY: hidden ? nil : sample.rightAnkleY,
                hipY: sample.hipY
            )
        }
        let events = detector.detect(samples: occluded)
        XCTAssertEqual(events.filter { $0.kind == .takeoff }.count, 3)
        XCTAssertEqual(events.filter { $0.kind == .landing }.count, 3)
    }
}

extension TakeoffLandingDetectorTests {
    /// Step-hop gait: feet are phase-offset, flight is only the overlap.
    func testPhaseOffsetFeetFlightOverlap() {
        let fps = 30.0
        var samples: [PoseFrameSample] = []
        // Left foot airborne frames 10..<25, right foot 15..<30, repeating
        // every 40 frames. Global flight: takeoff 14, landing 25, etc.
        for frame in 0..<120 {
            let phase = frame % 40
            func height(airborne: ClosedRange<Int>) -> Double {
                guard airborne.contains(phase) else { return 0.10 }
                let progress = Double(phase - airborne.lowerBound + 1)
                    / Double(airborne.count + 1)
                return 0.10 + 0.09 * 4 * progress * (1 - progress)
            }
            samples.append(PoseFrameSample(
                moment: FrameMoment(
                    frameIndex: frame,
                    timestampSeconds: Double(frame) / fps
                ),
                leftAnkleY: height(airborne: 10...24),
                rightAnkleY: height(airborne: 15...29) + 0.005,
                hipY: 0.45
            ))
        }
        let events = detector.detect(samples: samples)
        XCTAssertEqual(
            events.filter { $0.kind == .takeoff }.map(\.moment.frameIndex),
            [14, 54, 94]
        )
        XCTAssertEqual(
            events.filter { $0.kind == .landing }.map(\.moment.frameIndex),
            [25, 65, 105]
        )
    }
}

extension TakeoffLandingDetectorTests {
    /// Vision swaps left/right labels when feet cross; identity
    /// correction by X continuity must recover the same events.
    func testSwappedLabelsRecoveredByIdentityCorrection() {
        let signal = skippingSignal(framesPerSecond: 30, jumps: 3)
        let swapped = signal.samples.enumerated().map { index, sample in
            let flip = index >= signal.samples.count / 2
            return PoseFrameSample(
                moment: sample.moment,
                leftAnkleY: flip ? sample.rightAnkleY : sample.leftAnkleY,
                rightAnkleY: flip ? sample.leftAnkleY : sample.rightAnkleY,
                hipY: sample.hipY,
                leftAnkleX: flip ? 0.60 : 0.40,
                rightAnkleX: flip ? 0.40 : 0.60
            )
        }
        let events = detector.detect(samples: swapped)
        XCTAssertEqual(
            events.filter { $0.kind == .takeoff }.map(\.moment.frameIndex),
            signal.takeoffs
        )
        XCTAssertEqual(
            events.filter { $0.kind == .landing }.map(\.moment.frameIndex),
            signal.landings
        )
    }
}

extension TakeoffLandingDetectorTests {
    /// The feet's airborne intervals just touch, so the ankle-overlap
    /// test rejects the flight. A clear hip arc over the same frames
    /// recovers it, with event frames still coming from the feet and
    /// reduced confidence. With a flat hip signal, nothing is invented.
    func testHipArcRecoversFlightWhenAnkleOverlapJustMisses() {
        func samples(hipArc: Bool) -> [PoseFrameSample] {
            (0..<80).map { frame in
                func height(airborne: ClosedRange<Int>) -> Double {
                    guard airborne.contains(frame) else { return 0.10 }
                    let progress = Double(frame - airborne.lowerBound + 1)
                        / Double(airborne.count + 1)
                    return 0.10 + 0.09 * 4 * progress * (1 - progress)
                }
                // Ballistic hip arc peaking at frame 21, inside the
                // would-be flight phase.
                let hipOffset = hipArc && abs(frame - 21) < 15
                    ? 0.06 * (1 - pow(Double(frame - 21) / 15.0, 2))
                    : 0
                return PoseFrameSample(
                    moment: FrameMoment(
                        frameIndex: frame,
                        timestampSeconds: Double(frame) / 30
                    ),
                    leftAnkleY: height(airborne: 10...20),
                    rightAnkleY: height(airborne: 21...31) + 0.005,
                    hipY: 0.45 + hipOffset
                )
            }
        }

        let recovered = detector.detect(samples: samples(hipArc: true))
        XCTAssertEqual(
            recovered.filter { $0.kind == .takeoff }.map(\.moment.frameIndex),
            [20]
        )
        XCTAssertEqual(
            recovered.filter { $0.kind == .landing }.map(\.moment.frameIndex),
            [21]
        )
        // Recovered events carry lower confidence than direct overlap.
        XCTAssertTrue(recovered.allSatisfy { $0.confidence < 1 })

        XCTAssertTrue(detector.detect(samples: samples(hipArc: false)).isEmpty)
    }

    /// Long standing segments before and after the movement must not
    /// dominate the calibration percentiles: the same jumps, shifted by
    /// 300 standing frames on each side, give the same event frames.
    func testLongStandingSegmentsDoNotSkewCalibration() {
        let signal = skippingSignal(framesPerSecond: 30, jumps: 3)
        let standing = 300
        var samples: [PoseFrameSample] = []
        func standingSample(frame: Int) -> PoseFrameSample {
            PoseFrameSample(
                moment: FrameMoment(
                    frameIndex: frame,
                    timestampSeconds: Double(frame) / 30
                ),
                leftAnkleY: 0.10,
                rightAnkleY: 0.105,
                hipY: 0.45
            )
        }
        samples += (0..<standing).map(standingSample)
        samples += signal.samples.map { sample in
            PoseFrameSample(
                moment: FrameMoment(
                    frameIndex: sample.moment.frameIndex + standing,
                    timestampSeconds: Double(sample.moment.frameIndex + standing) / 30
                ),
                leftAnkleY: sample.leftAnkleY,
                rightAnkleY: sample.rightAnkleY,
                hipY: sample.hipY
            )
        }
        let end = standing + signal.samples.count
        samples += (end..<(end + standing)).map(standingSample)

        let events = detector.detect(samples: samples)
        XCTAssertEqual(
            events.filter { $0.kind == .takeoff }.map(\.moment.frameIndex),
            signal.takeoffs.map { $0 + standing }
        )
        XCTAssertEqual(
            events.filter { $0.kind == .landing }.map(\.moment.frameIndex),
            signal.landings.map { $0 + standing }
        )
    }

    /// With a slow vertical onset/offset (sin^4 bump), height alone
    /// places both contact frames one frame late/early. Horizontal
    /// swing motion — a stance foot is fixed, a swing foot moves fast —
    /// sharpens both transitions by one frame toward the true contact.
    func testHorizontalMotionSharpensContactFrames() {
        func samples(withX: Bool) -> [PoseFrameSample] {
            var result: [PoseFrameSample] = []
            for cycle in 0..<3 {
                for phase in 0..<40 {
                    let frame = cycle * 40 + phase
                    var height = 0.10
                    var positionX = 0.10 + Double(cycle) * 0.15
                    if (10...24).contains(phase) {
                        let progress = Double(phase - 9) / 16.0
                        height = 0.10
                            + 0.09 * pow(sin(Double.pi * progress), 4)
                        positionX += 0.15 * Double(phase - 9) / 15.0
                    } else if phase > 24 {
                        positionX += 0.15
                    }
                    result.append(PoseFrameSample(
                        moment: FrameMoment(
                            frameIndex: frame,
                            timestampSeconds: Double(frame) / 30
                        ),
                        leftAnkleY: height,
                        rightAnkleY: height + 0.005,
                        hipY: 0.45,
                        leftAnkleX: withX ? positionX : nil,
                        rightAnkleX: withX ? positionX + 0.05 : nil
                    ))
                }
            }
            return result
        }

        let withX = detector.detect(samples: samples(withX: true))
        XCTAssertEqual(
            withX.filter { $0.kind == .takeoff }.map(\.moment.frameIndex),
            [11, 51, 91]
        )
        XCTAssertEqual(
            withX.filter { $0.kind == .landing }.map(\.moment.frameIndex),
            [23, 63, 103]
        )

        let withoutX = detector.detect(samples: samples(withX: false))
        XCTAssertEqual(
            withoutX.filter { $0.kind == .takeoff }.map(\.moment.frameIndex),
            [12, 52, 92]
        )
        XCTAssertEqual(
            withoutX.filter { $0.kind == .landing }.map(\.moment.frameIndex),
            [22, 62, 102]
        )
    }

    /// A two-frame pose gap inside a jump is interpolated and changes
    /// nothing; a long gap over a whole jump is treated as unknown, so
    /// that jump is missed rather than fabricated from carried-forward
    /// heights.
    func testShortGapInterpolatedLongGapNotFabricated() {
        let signal = skippingSignal(framesPerSecond: 30, jumps: 3)
        func hiding(frames: ClosedRange<Int>) -> [PoseFrameSample] {
            signal.samples.map { sample in
                guard frames.contains(sample.moment.frameIndex) else {
                    return sample
                }
                return PoseFrameSample(
                    moment: sample.moment,
                    leftAnkleY: nil,
                    rightAnkleY: nil,
                    hipY: sample.hipY
                )
            }
        }

        let shortGap = detector.detect(
            samples: hiding(
                frames: (signal.takeoffs[0] + 3)...(signal.takeoffs[0] + 4)
            )
        )
        XCTAssertEqual(
            shortGap.filter { $0.kind == .takeoff }.map(\.moment.frameIndex),
            signal.takeoffs
        )
        XCTAssertEqual(
            shortGap.filter { $0.kind == .landing }.map(\.moment.frameIndex),
            signal.landings
        )

        let longGap = detector.detect(
            samples: hiding(
                frames: (signal.takeoffs[1] - 1)...(signal.landings[1] + 1)
            )
        )
        XCTAssertEqual(
            longGap.filter { $0.kind == .takeoff }.map(\.moment.frameIndex),
            [signal.takeoffs[0], signal.takeoffs[2]]
        )
        XCTAssertEqual(
            longGap.filter { $0.kind == .landing }.map(\.moment.frameIndex),
            [signal.landings[0], signal.landings[2]]
        )
    }
}
