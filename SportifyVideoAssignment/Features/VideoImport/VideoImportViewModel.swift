import Combine
import Foundation
import UIKit

/// The assignment has two independent tasks; the user picks one
/// before importing, and only that analysis runs on the video.
enum AnalysisTask: String, CaseIterable, Identifiable {
    case takeoffLanding = "Takeoff / Landing"
    case racketContact = "Racket Contact"
    var id: String { rawValue }
}

@MainActor
final class VideoImportViewModel: ObservableObject {
    @Published var selectedTask: AnalysisTask = .takeoffLanding
    @Published private(set) var fileName: String?
    @Published private(set) var metadata: VideoMetadata?
    @Published private(set) var frameCount: Int?
    @Published private(set) var firstFrameImage: UIImage?
    @Published private(set) var progress: Double = 0
    @Published private(set) var isProcessing = false
    @Published var errorMessage: String?
    @Published private(set) var contactEvents: [DetectedContactEvent] = []
    @Published private(set) var analysisSummary: String?
    @Published private(set) var racketContact: RacketContactResult?
    @Published private(set) var ballPointCount = 0
    @Published private(set) var racketContactImage: UIImage?
    @Published private(set) var racketBounceImage: UIImage?
    @Published private(set) var ballPoints: [BallPoint] = []

#if DEBUG
    // Detector tuning, exposed in debug builds only so threshold
    // sensitivity can be explored on a real video without re-importing
    // it. The shipped defaults are the detector's fixed defaults and
    // are never adjusted per video.
    @Published var minimumAirborneDuration = 0.06
    @Published var minimumContactDuration = 0.04
    @Published var highThresholdFraction = 0.35
    @Published var velocityThresholdFraction = 0.47
#endif

    private var lastSamples: [PoseFrameSample] = []
    private var thumbnails: [Int: Data] = [:]

    private var detector: TakeoffLandingDetector {
        var detector = TakeoffLandingDetector()
#if DEBUG
        detector.minimumAirborneDuration = minimumAirborneDuration
        detector.minimumContactDuration = minimumContactDuration
        detector.highThresholdFraction = highThresholdFraction
        detector.velocityThresholdFraction = velocityThresholdFraction
#endif
        return detector
    }

    /// Plain-text results for sharing (AirDrop, mail, notes):
    /// every detected moment with frame number and timestamp.
    /// Frame numbers are 0-based; timestamps are relative to the
    /// first frame.
    var resultsSummary: String {
        var lines = [
            "Sportify Video — \(selectedTask.rawValue)",
            "File: \(fileName ?? "-")",
            "Frame numbers are 0-based; timestamps relative to first frame.",
            ""
        ]
        switch selectedTask {
        case .takeoffLanding:
            for event in contactEvents {
                lines.append(
                    "\(event.title): frame \(event.moment.frameIndex), "
                        + event.moment.formattedTimestamp
                )
            }
        case .racketContact:
            if let contact = racketContact {
                lines.append(
                    "Racket contact: frame \(contact.contact.frameIndex), "
                        + contact.contact.formattedTimestamp
                )
            } else {
                lines.append("No racket contact detected.")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Event frame images written to temporary files, for sharing
    /// them all together (AirDrop, mail).
    func eventFrameURLs() -> [URL] {
        contactEvents.compactMap { event in
            guard let image = event.image,
                  let data = image.jpegData(compressionQuality: 0.9)
            else { return nil }
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent(
                    "\(event.title)-frame-\(event.moment.frameIndex).jpg"
                )
            try? data.write(to: url)
            return url
        }
    }

    /// Re-runs detection on the retained pose samples.
    func rerunDetection() {
        guard !lastSamples.isEmpty, let frameCount else { return }
        contactEvents = detector.detect(samples: lastSamples).map { event in
            DetectedContactEvent(
                kind: event.kind,
                moment: event.moment,
                image: thumbnails[event.moment.frameIndex].flatMap(UIImage.init(data:))
            )
        }
        analysisSummary = summary(samples: lastSamples, frames: frameCount)
    }

#if DEBUG
    /// CSV of pose samples for offline analysis. Numbers only, no video:
    /// frame, timestamp, left/right ankle and hip normalised heights.
    func poseSamplesCSV() -> String {
        var lines = ["frame,time,leftAnkleY,rightAnkleY,hipY,leftAnkleX,rightAnkleX,leftConf,rightConf"]
        for sample in lastSamples {
            func field(_ value: Double?) -> String {
                value.map { String(format: "%.4f", $0) } ?? ""
            }
            lines.append(
                "\(sample.moment.frameIndex),"
                    + String(format: "%.3f", sample.moment.timestampSeconds)
                    + ",\(field(sample.leftAnkleY)),\(field(sample.rightAnkleY))"
                    + ",\(field(sample.hipY)),\(field(sample.leftAnkleX))"
                    + ",\(field(sample.rightAnkleX))"
                    + ",\(field(sample.leftAnkleConfidence))"
                    + ",\(field(sample.rightAnkleConfidence))"
            )
        }
        return lines.joined(separator: "\n")
    }

    func resetTuning() {
        minimumAirborneDuration = 0.06
        minimumContactDuration = 0.04
        highThresholdFraction = 0.35
        velocityThresholdFraction = 0.47
    }
#endif

    private let extractor = VideoFrameExtractor()
    private var processingTask: Task<Void, Never>?
    /// Incremented on every new import or cancellation. Only the task whose
    /// generation is still current may publish results, so a superseded
    /// import can never overwrite the state of the one that replaced it.
    private var generation = 0

    /// Imports a video from a URL the app can already read
    /// (a Photos copy in the temporary directory). The copy is deleted
    /// when processing finishes: the assignment videos are confidential
    /// and must not linger in the sandbox.
    func importVideo(at url: URL) {
        let current = beginImport(fileName: url.lastPathComponent)
        processingTask = Task {
            await run(generation: current) {
                try await self.process(url: url, generation: current)
            }
        }
    }

    /// Imports a video picked from Files. The copy into the sandbox runs
    /// off the main actor so a large file cannot freeze the UI, while
    /// security-scoped access is held for the whole copy.
    func importFile(at url: URL) {
        let current = beginImport(fileName: url.lastPathComponent)
        processingTask = Task {
            await run(generation: current) {
                let copy = try await Task.detached(priority: .userInitiated) {
                    let accessing = url.startAccessingSecurityScopedResource()
                    defer {
                        if accessing {
                            url.stopAccessingSecurityScopedResource()
                        }
                    }
                    let destination = FileManager.default.temporaryDirectory
                        .appendingPathComponent(UUID().uuidString)
                        .appendingPathExtension(url.pathExtension)
                    try FileManager.default.copyItem(at: url, to: destination)
                    return destination
                }.value
                try await self.process(url: copy, generation: current)
            }
        }
    }

    func cancelProcessing() {
        generation += 1
        processingTask?.cancel()
        isProcessing = false
    }

    private func beginImport(fileName: String) -> Int {
        processingTask?.cancel()
        generation += 1
        self.fileName = fileName
        metadata = nil
        frameCount = nil
        firstFrameImage = nil
        progress = 0
        errorMessage = nil
        contactEvents = []
        analysisSummary = nil
        racketContact = nil
        racketContactImage = nil
        racketBounceImage = nil
        ballPointCount = 0
        ballPoints = []
        lastSamples = []
        thumbnails = [:]
        isProcessing = true
        return generation
    }

    private func run(
        generation current: Int,
        operation: () async throws -> Void
    ) async {
        do {
            try await operation()
        } catch is CancellationError {
            // A newer import replaced this one; stay silent.
        } catch {
            if current == generation {
                errorMessage = error.localizedDescription
            }
        }
        if current == generation {
            isProcessing = false
        }
    }

    private func process(url: URL, generation current: Int) async throws {
        // The temporary copy belongs to this import alone and is removed
        // however processing ends: success, failure, or cancellation.
        defer { try? FileManager.default.removeItem(at: url) }

        let metadata = try await extractor.metadata(for: url)
        guard current == generation else { return }
        self.metadata = metadata

        let firstFrame = FirstFrameBox()
        let footSamples = FootSampleBox()
        let tracker = BodyPoseFootTracker(
            preferredTransform: metadata.preferredTransform
        )
        let ballTracker = BallTrajectoryTracker(
            preferredTransform: metadata.preferredTransform
        )
        let selectedTask = self.selectedTask
        let count = try await extractor.processFrames(
            in: url,
            progress: { [weak self] value in
                Task { @MainActor in
                    guard let self, current == self.generation else { return }
                    // Progress callbacks may land out of order; never go back.
                    self.progress = max(self.progress, value)
                }
            },
            handler: { frame in
                if frame.moment.frameIndex == 0,
                   let cgImage = FrameImageConverter.cgImage(
                       from: frame.pixelBuffer,
                       preferredTransform: metadata.preferredTransform
                   ) {
                    firstFrame.image = UIImage(cgImage: cgImage)
                }
                // Retain JPEG previews under a hard byte cap so tuning can
                // re-detect instantly without holding decoded bitmaps.
                if footSamples.thumbnailBytes < 24_000_000,
                   let thumbnail = FrameImageConverter.thumbnailJPEG(
                       from: frame.pixelBuffer,
                       preferredTransform: metadata.preferredTransform
                   ) {
                    footSamples.thumbnails[frame.moment.frameIndex] = thumbnail
                    footSamples.thumbnailBytes += thumbnail.count
                }
                switch selectedTask {
                case .takeoffLanding:
                    if let sample = tracker.sample(
                        from: frame.pixelBuffer, moment: frame.moment
                    ) {
                        footSamples.samples.append(sample)
                    }
                case .racketContact:
                    ballTracker.process(
                        sampleBuffer: frame.sampleBuffer, moment: frame.moment
                    )
                }
            }
        )
        guard current == generation else { return }
        frameCount = count
        firstFrameImage = firstFrame.image
        lastSamples = footSamples.samples
        thumbnails = footSamples.thumbnails
        if selectedTask == .racketContact {
            let ballPoints = ballTracker.collectPoints()
            ballPointCount = ballPoints.count
            self.ballPoints = RacketContactDetector.removingOutliers(ballPoints)
            racketContact = RacketContactDetector().detect(points: ballPoints)
            racketContactImage = racketContact.flatMap {
                thumbnails[$0.contact.frameIndex].flatMap(UIImage.init(data:))
            }
            racketBounceImage = racketContact.flatMap {
                thumbnails[$0.bounce.frameIndex].flatMap(UIImage.init(data:))
            }
        } else {
            rerunDetection()
        }
    }

    /// Ball position at a frame, for marking it on the frame image.
    /// Exact frame only: silently borrowing a neighbouring frame's
    /// point would mark a position the ball was not in.
    func ballPoint(atFrame frame: Int) -> BallPoint? {
        ballPoints.first { $0.moment.frameIndex == frame }
    }

    private func summary(samples: [PoseFrameSample], frames: Int) -> String {
#if DEBUG
        // Developer diagnostics for tuning and offline analysis.
        let heights = samples.flatMap { [$0.leftAnkleY, $0.rightAnkleY].compactMap { $0 } }
        guard let lowest = heights.min(), let highest = heights.max() else {
            return "Pose samples: 0/\(frames) frames"
        }
        let runs = detector.runCounts(samples: samples)
        return String(
            format: "Pose samples: %d/%d frames · ankle height %.3f–%.3f · "
                + "airborne runs L %d / R %d · events %d",
            samples.count, frames, lowest, highest,
            runs.left, runs.right, contactEvents.count
        )
#else
        let takeoffs = contactEvents.filter { $0.kind == .takeoff }.count
        let landings = contactEvents.filter { $0.kind == .landing }.count
        return "\(takeoffs) takeoffs · \(landings) landings"
#endif
    }

}

/// Mutable box so the streaming handler can hand the first frame back
/// without capturing a `var` across concurrency domains.
private final class FirstFrameBox {
    var image: UIImage?
}

/// A detected takeoff/landing with its frame image for display and export.
struct DetectedContactEvent: Identifiable {
    let kind: FootContactEventKind
    let moment: FrameMoment
    let image: UIImage?

    var id: String { "\(kind.rawValue)-\(moment.frameIndex)" }
    var title: String { kind == .takeoff ? "Takeoff" : "Landing" }
}

private final class FootSampleBox {
    var samples: [PoseFrameSample] = []
    var thumbnails: [Int: Data] = [:]
    var thumbnailBytes = 0
}
