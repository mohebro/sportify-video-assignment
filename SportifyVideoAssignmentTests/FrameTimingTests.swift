import XCTest
@testable import SportifyVideoAssignment

final class FrameTimingTests: XCTestCase {
    func testFirstFrameIsIndexZeroAtTimeZero() {
        XCTAssertEqual(
            FrameTiming.timestampSeconds(frameIndex: 0, framesPerSecond: 30),
            0,
            accuracy: 0.000_001
        )
    }

    func testTimestampForFrameAt30Fps() {
        // Frame 70 at 30 fps is presented at 70/30 = 2.333... seconds.
        XCTAssertEqual(
            FrameTiming.timestampSeconds(frameIndex: 70, framesPerSecond: 30),
            2.333_333,
            accuracy: 0.000_001
        )
    }

    func testFrameIndexRoundsToNearestFrame() {
        XCTAssertEqual(
            FrameTiming.frameIndex(timestampSeconds: 2.345, framesPerSecond: 30),
            70
        )
        XCTAssertEqual(
            FrameTiming.frameIndex(timestampSeconds: 2.36, framesPerSecond: 30),
            71
        )
    }

    func testIndexAndTimestampRoundTrip() {
        for fps in [24.0, 25.0, 30.0, 60.0, 120.0, 240.0] {
            for index in [0, 1, 59, 123, 1_000] {
                let seconds = FrameTiming.timestampSeconds(
                    frameIndex: index,
                    framesPerSecond: fps
                )
                XCTAssertEqual(
                    FrameTiming.frameIndex(
                        timestampSeconds: seconds,
                        framesPerSecond: fps
                    ),
                    index,
                    "round trip failed for frame \(index) at \(fps) fps"
                )
            }
        }
    }

    func testZeroFrameRateDoesNotDivideByZero() {
        XCTAssertEqual(
            FrameTiming.timestampSeconds(frameIndex: 10, framesPerSecond: 0),
            0
        )
        XCTAssertEqual(
            FrameTiming.frameIndex(timestampSeconds: 1, framesPerSecond: 0),
            0
        )
    }

    func testFormattedTimestampHasMillisecondPrecision() {
        XCTAssertEqual(FrameTiming.formattedTimestamp(seconds: 2.345), "2.345 s")
        XCTAssertEqual(FrameTiming.formattedTimestamp(seconds: 0), "0.000 s")
        XCTAssertEqual(FrameTiming.formattedTimestamp(seconds: 12.3), "12.300 s")
    }

    func testFrameMomentDisplayLabel() {
        let moment = FrameMoment(frameIndex: 70, timestampSeconds: 2.333_333)
        XCTAssertEqual(moment.displayLabel, "Frame 70 · 2.333 s")
    }

    func testEstimatedFrameCount() {
        let metadata = VideoMetadata(
            durationSeconds: 4.0,
            nominalFrameRate: 30,
            naturalSize: CGSize(width: 1920, height: 1080),
            displaySize: CGSize(width: 1920, height: 1080),
            preferredTransform: .identity
        )
        XCTAssertEqual(metadata.estimatedFrameCount, 120)
        XCTAssertEqual(metadata.resolutionText, "1920 × 1080")
    }
}
