import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct VideoImportView: View {
    @StateObject private var viewModel = VideoImportViewModel()
    @State private var photosItem: PhotosPickerItem?
    @State private var isShowingFileImporter = false

    var body: some View {
        List {
            Section("Task") {
                Picker("Analysis", selection: $viewModel.selectedTask) {
                    ForEach(AnalysisTask.allCases) { task in
                        Text(task.rawValue).tag(task)
                    }
                }
                .pickerStyle(.segmented)
            }
            Section("Video") {
                PhotosPicker(selection: $photosItem, matching: .videos) {
                    Label("Choose from Photos", systemImage: "photo.on.rectangle")
                }
                Button {
                    isShowingFileImporter = true
                } label: {
                    Label("Choose from Files", systemImage: "folder")
                }
                if let fileName = viewModel.fileName {
                    LabeledContent("File", value: fileName)
                }
            }

#if DEBUG
            if viewModel.analysisSummary != nil {
                Section("Detector tuning") {
                    tuningSlider(
                        "Min airborne (s)",
                        value: $viewModel.minimumAirborneDuration,
                        range: 0.02...0.15
                    )
                    tuningSlider(
                        "Min contact (s)",
                        value: $viewModel.minimumContactDuration,
                        range: 0.01...0.12
                    )
                    tuningSlider(
                        "Height threshold",
                        value: $viewModel.highThresholdFraction,
                        range: 0.10...0.60
                    )
                    tuningSlider(
                        "Velocity threshold",
                        value: $viewModel.velocityThresholdFraction,
                        range: 0.05...0.50
                    )
                    Button("Apply") {
                        viewModel.rerunDetection()
                    }
                    Button("Reset tuning") {
                        viewModel.resetTuning()
                    }
                    Button("Copy pose samples (CSV)") {
                        UIPasteboard.general.string = viewModel.poseSamplesCSV()
                    }
                }
            }

#endif

            if let metadata = viewModel.metadata {
                Section("Metadata") {
                    LabeledContent("Duration", value: metadata.durationText)
                    LabeledContent("Frame rate", value: metadata.frameRateText)
                    LabeledContent("Resolution", value: metadata.resolutionText)
                    LabeledContent(
                        "Estimated frames",
                        value: "\(metadata.estimatedFrameCount)"
                    )
                }
            }

            if viewModel.isProcessing {
                Section("Reading frames") {
                    ProgressView(value: viewModel.progress)
                    Button("Cancel", role: .destructive) {
                        viewModel.cancelProcessing()
                    }
                }
            }

            if let frameCount = viewModel.frameCount {
                Section("Frames") {
                    LabeledContent("Decoded frames", value: "\(frameCount)")
                    if let image = viewModel.firstFrameImage {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .accessibilityLabel("First frame of the video")
                    }
                }
            }

            if viewModel.selectedTask == .racketContact, viewModel.frameCount != nil {
                Section("Racket contact") {
                    if let contact = viewModel.racketContact {
                        Text(
                            "Bounce frame \(contact.bounce.frameIndex) · "
                                + contact.bounce.formattedTimestamp
                        )
                        if let image = viewModel.racketBounceImage {
                            BallMarkedImage(
                                image: image,
                                point: viewModel.ballPoint(
                                    atFrame: contact.bounce.frameIndex
                                )
                            )
                            .accessibilityLabel(
                                "Bounce frame "
                                    + "\(contact.bounce.frameIndex)"
                            )
                        }
                        Text(
                            "Contact frame \(contact.contact.frameIndex) · "
                                + contact.contact.formattedTimestamp
                        )
                        .font(.headline)
                        if let image = viewModel.racketContactImage {
                            BallMarkedImage(
                                image: image,
                                point: viewModel.ballPoint(
                                    atFrame: contact.contact.frameIndex
                                )
                            )
                            .accessibilityLabel(
                                "Racket contact frame "
                                    + "\(contact.contact.frameIndex)"
                            )
                            ShareLink(
                                item: Image(uiImage: image),
                                preview: SharePreview(
                                    "Racket contact frame "
                                        + "\(contact.contact.frameIndex)",
                                    image: Image(uiImage: image)
                                )
                            ) {
                                Label(
                                    "Save / Share Frame",
                                    systemImage: "square.and.arrow.up"
                                )
                            }
                        }
                    } else {
                        Text(
                            "No racket contact detected "
                                + "(\(viewModel.ballPointCount) ball points)"
                        )
                        .foregroundStyle(.secondary)
                    }
                }
            }
            if viewModel.selectedTask == .takeoffLanding, let summary = viewModel.analysisSummary {
                Section("Takeoff / Landing") {
                    Text(summary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if viewModel.contactEvents.isEmpty {
                        Text("No takeoff or landing detected.")
                    }
                    ForEach(viewModel.contactEvents) { event in
                        VStack(alignment: .leading, spacing: 8) {
                            LabeledContent(
                                event.title,
                                value: "Frame \(event.moment.frameIndex) · "
                                    + FrameTiming.formattedTimestamp(
                                        seconds: event.moment.timestampSeconds
                                    )
                            )
                            if let image = event.image {
                                Image(uiImage: image)
                                    .resizable()
                                    .scaledToFit()
                                    .accessibilityLabel(
                                        "\(event.title) frame \(event.moment.frameIndex)"
                                    )
                                // Save or share the labelled event frame.
                                ShareLink(
                                    item: Image(uiImage: image),
                                    preview: SharePreview(
                                        "\(event.title) frame "
                                            + "\(event.moment.frameIndex)",
                                        image: Image(uiImage: image)
                                    )
                                ) {
                                    Label(
                                        "Save / share frame",
                                        systemImage: "square.and.arrow.up"
                                    )
                                }
                            }
                        }
                    }
                }
            }

            if let errorMessage = viewModel.errorMessage {
                Section {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                }
            }
        }
        .navigationTitle("Sportify Video")
        .onChange(of: photosItem) { newItem in
            guard let newItem else { return }
            Task {
                do {
                    if let movie = try await newItem.loadTransferable(
                        type: ImportedMovie.self
                    ) {
                        viewModel.importVideo(at: movie.url)
                    }
                } catch {
                    viewModel.errorMessage = error.localizedDescription
                }
            }
        }
        .fileImporter(
            isPresented: $isShowingFileImporter,
            allowedContentTypes: [.movie]
        ) { result in
            switch result {
            case .success(let url):
                viewModel.importFile(at: url)
            case .failure(let error):
                viewModel.errorMessage = error.localizedDescription
            }
        }
    }
}

private extension VideoImportView {
    func tuningSlider(
        _ title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>
    ) -> some View {
        VStack(alignment: .leading) {
            LabeledContent(title, value: String(format: "%.3f", value.wrappedValue))
            Slider(value: value, in: range)
        }
    }
}

#Preview {
    NavigationStack {
        VideoImportView()
    }
}


/// Frame image with the detected ball position marked. Vision
/// coordinates are normalised with a bottom-left origin, so the
/// marker's y is flipped for SwiftUI's top-left origin.
struct BallMarkedImage: View {
    let image: UIImage
    let point: BallPoint?

    var body: some View {
        GeometryReader { geometry in
            // The image is letterboxed inside the container; the
            // marker must be placed in the displayed image rect,
            // not the container, or it drifts off the ball.
            let imageAspect = image.size.width / max(1, image.size.height)
            let containerAspect = geometry.size.width
                / max(1, geometry.size.height)
            let displayedWidth = containerAspect > imageAspect
                ? geometry.size.height * imageAspect
                : geometry.size.width
            let displayedHeight = containerAspect > imageAspect
                ? geometry.size.height
                : geometry.size.width / imageAspect
            let originX = (geometry.size.width - displayedWidth) / 2
            let originY = (geometry.size.height - displayedHeight) / 2
            ZStack {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                if let point {
                    Circle()
                        .stroke(Color.red, lineWidth: 3)
                        .frame(width: 36, height: 36)
                        .position(
                            x: originX + point.x * displayedWidth,
                            y: originY + (1 - point.y) * displayedHeight
                        )
                }
            }
        }
        .aspectRatio(
            image.size.width / max(1, image.size.height),
            contentMode: .fit
        )
    }
}
