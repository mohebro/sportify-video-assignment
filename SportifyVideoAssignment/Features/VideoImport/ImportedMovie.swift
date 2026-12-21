import CoreTransferable
import Foundation
import UniformTypeIdentifiers

/// A video picked from the Photos library, copied into a temporary file.
///
/// The assignment videos are never bundled with the app or committed to the
/// repository; the user picks them from Photos or Files at run time.
struct ImportedMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let copy = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(received.file.pathExtension)
            try FileManager.default.copyItem(at: received.file, to: copy)
            return ImportedMovie(url: copy)
        }
    }
}
