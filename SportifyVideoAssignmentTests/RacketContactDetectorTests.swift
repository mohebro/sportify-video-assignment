import XCTest
@testable import SportifyVideoAssignment

final class RacketContactDetectorTests: XCTestCase {
    private let detector = RacketContactDetector()

    /// Synthetic ball: falls, bounces at `bounceFrame`, rises on a
    /// parabola, then the racket reverses it at `contactFrame`.
    private func signal(
        fps: Double, bounceFrame: Int, contactFrame: Int, frames: Int
    ) -> [BallPoint] {
        (0..<frames).map { frame in
            let t = Double(frame) / fps
            let bounceT = Double(bounceFrame) / fps
            let contactT = Double(contactFrame) / fps
            let x: Double
            let y: Double
            if frame <= bounceFrame {
                x = 0.2 + 0.3 * t
                y = 0.1 + 0.8 * (bounceT - t) * (bounceT - t)
            } else if frame <= contactFrame {
                let dt = t - bounceT
                x = 0.2 + 0.3 * t
                y = 0.1 + 0.9 * dt - 1.2 * dt * dt
            } else {
                let dt = t - contactT
                let contactX = 0.2 + 0.3 * contactT
                let contactY = 0.1 + 0.9 * (contactT - bounceT)
                    - 1.2 * (contactT - bounceT) * (contactT - bounceT)
                x = contactX - 0.5 * dt
                y = contactY + 0.4 * dt - 1.2 * dt * dt
            }
            return BallPoint(
                moment: FrameMoment(frameIndex: frame, timestampSeconds: t),
                x: x, y: y
            )
        }
    }

    func testFindsContactAfterBounceAt30fps() {
        let points = signal(fps: 30, bounceFrame: 15, contactFrame: 35, frames: 60)
        let result = detector.detect(points: points)
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.bounce.frameIndex ?? -99, 15, accuracy: 2)
        XCTAssertEqual(result?.contact.frameIndex ?? -99, 35, accuracy: 2)
    }

    func testSameContactAt60And240fps() {
        for fps in [60.0, 240.0] {
            let bounce = Int(0.5 * fps)
            let contact = Int(0.5 * fps) + Int(20.0 / 30.0 * fps)
            let points = signal(
                fps: fps, bounceFrame: bounce,
                contactFrame: contact, frames: Int(2 * fps)
            )
            let result = detector.detect(points: points)
            XCTAssertNotNil(result, "fps \(fps)")
            let tolerance = max(2, Int(fps / 15))
            XCTAssertEqual(
                result?.contact.frameIndex ?? -99, contact,
                accuracy: tolerance, "fps \(fps)"
            )
        }
    }

    func testNoisyPointsStillFindContact() {
        let points = signal(fps: 30, bounceFrame: 15, contactFrame: 35, frames: 60)
            .enumerated().map { index, point in
                BallPoint(
                    moment: point.moment,
                    x: point.x + 0.003 * sin(Double(index) * 12.9898),
                    y: point.y + 0.003 * cos(Double(index) * 78.233)
                )
            }
        let result = detector.detect(points: points)
        XCTAssertEqual(result?.bounce.frameIndex ?? -99, 15, accuracy: 2)
        XCTAssertEqual(result?.contact.frameIndex ?? -99, 35, accuracy: 2)
    }

    func testSparseIrregularPointsStillFindContact() {
        let all = signal(fps: 30, bounceFrame: 15, contactFrame: 35, frames: 60)
        let points = all.enumerated().compactMap { index, point in
            index % 3 == 0 || index == 34 || index == 36 ? point : nil
        }
        let result = detector.detect(points: points)
        XCTAssertEqual(result?.bounce.frameIndex ?? -99, 15, accuracy: 2)
        XCTAssertEqual(result?.contact.frameIndex ?? -99, 35, accuracy: 2)
    }

    func testExactContactFrameAt240fps() {
        let bounce = 120
        let contact = 120 + 160
        let points = signal(
            fps: 240, bounceFrame: bounce, contactFrame: contact, frames: 480
        )
        let result = detector.detect(points: points)
        XCTAssertEqual(result?.bounce.frameIndex ?? -99, bounce, accuracy: 2)
        XCTAssertEqual(result?.contact.frameIndex ?? -99, contact, accuracy: 2)
    }

    func testSecondBounceIsNotReportedAsContact() {
        // Bounce at 15, second bounce at 40, racket contact at 55
        // mid-rise, with continuous position through the contact.
        let points: [BallPoint] = (0..<90).map { frame in
            let t = Double(frame) / 30
            let x = 0.1 + 0.25 * t
            let y: Double
            if frame <= 15 {
                let dt = Double(15 - frame) / 30
                y = 0.1 + 0.8 * dt * dt
            } else if frame <= 40 {
                let dt = Double(frame - 15) / 30
                y = 0.1 + 1.0 * dt - 1.2 * dt * dt
            } else if frame <= 55 {
                let dt = Double(frame - 40) / 30
                y = 0.1 + 0.8 * dt - 1.2 * dt * dt
            } else {
                // Continuous with the rise at frame 55 (y = 0.2),
                // then the racket sends the ball back down.
                let dt = Double(frame - 55) / 30
                y = 0.2 - 0.5 * dt
            }
            return BallPoint(
                moment: FrameMoment(frameIndex: frame, timestampSeconds: t),
                x: frame <= 55 ? x : 0.1 + 0.25 * (55.0 / 30) - 0.5 * (t - 55.0 / 30),
                y: y
            )
        }
        let result = detector.detect(points: points)
        XCTAssertEqual(result?.bounce.frameIndex ?? -99, 15, accuracy: 2)
        XCTAssertEqual(result?.contact.frameIndex ?? -99, 55, accuracy: 2)
    }

    func testDirectionAndScaleInvariance() {
        let base = signal(fps: 30, bounceFrame: 15, contactFrame: 35, frames: 60)
        let mirrored = base.map {
            BallPoint(moment: $0.moment, x: 1 - $0.x, y: $0.y)
        }
        let shallow = base.map {
            BallPoint(moment: $0.moment, x: $0.x, y: 0.3 + 0.4 * ($0.y - 0.1))
        }
        for points in [mirrored, shallow] {
            let result = detector.detect(points: points)
            XCTAssertEqual(result?.bounce.frameIndex ?? -99, 15, accuracy: 2)
            XCTAssertEqual(result?.contact.frameIndex ?? -99, 35, accuracy: 2)
        }
    }

    func testCorruptEarlyPointsDoNotMoveBounceOrContact() {
        // First points track the wrong object, then the real ball
        // bounces and is hit. Early garbage must not move the result.
        var points = signal(fps: 30, bounceFrame: 15, contactFrame: 35, frames: 60)
        for index in 0..<5 {
            points[index] = BallPoint(
                moment: points[index].moment, x: 0.9, y: 0.9
            )
        }
        let result = detector.detect(points: points)
        XCTAssertEqual(result?.bounce.frameIndex ?? -99, 15, accuracy: 2)
        XCTAssertEqual(result?.contact.frameIndex ?? -99, 35, accuracy: 2)
    }

    func testOutlierPointMidFlightIsIgnored() {
        var points = signal(fps: 30, bounceFrame: 15, contactFrame: 35, frames: 60)
        points[25] = BallPoint(moment: points[25].moment, x: 0.9, y: 0.9)
        let result = detector.detect(points: points)
        XCTAssertEqual(result?.bounce.frameIndex ?? -99, 15, accuracy: 2)
        XCTAssertEqual(result?.contact.frameIndex ?? -99, 35, accuracy: 2)
    }

    func testOutlierBelowBounceIsIgnored() {
        var points = signal(fps: 30, bounceFrame: 15, contactFrame: 35, frames: 60)
        points[22] = BallPoint(
            moment: points[22].moment, x: points[22].x, y: 0.02
        )
        let result = detector.detect(points: points)
        XCTAssertEqual(result?.bounce.frameIndex ?? -99, 15, accuracy: 2)
        XCTAssertEqual(result?.contact.frameIndex ?? -99, 35, accuracy: 2)
    }

    func testBounceWithoutContactProducesNoResult() {
        // Contact frame beyond the recording: only the bounce parabola.
        let points = signal(fps: 30, bounceFrame: 15, contactFrame: 500, frames: 45)
        XCTAssertNil(detector.detect(points: points))
    }
}
