import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct VideoImportView: View {
    @StateObject private var viewModel = VideoImportViewModel()
    @State private var photosItem: PhotosPickerItem?
    @State private var isShowingFileImporter = false

    var body: some View {
        List {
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
            case .success(let urls):
                if let url = urls.first {
                    viewModel.importFile(at: url)
                }
            case .failure(let error):
                viewModel.errorMessage = error.localizedDescription
            }
        }
    }
}

#Preview {
    NavigationStack {
        VideoImportView()
    }
}
