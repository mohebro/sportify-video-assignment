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

    func testBounceWithoutContactProducesNoResult() {
        // Contact frame beyond the recording: only the bounce parabola.
        let points = signal(fps: 30, bounceFrame: 15, contactFrame: 500, frames: 45)
        XCTAssertNil(detector.detect(points: points))
    }
}
