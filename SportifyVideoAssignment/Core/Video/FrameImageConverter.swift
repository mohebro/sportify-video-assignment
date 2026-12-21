import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import ImageIO

/// Converts a decoded pixel buffer into a displayable image.
///
/// Only frames we actually show or save go through here; analysis works on
/// the pixel buffer directly, so we never pay the conversion cost per frame.
enum FrameImageConverter {
    private static let context = CIContext()

    static func cgImage(
        from pixelBuffer: CVPixelBuffer,
        preferredTransform: CGAffineTransform = .identity
    ) -> CGImage? {
        let image = CIImage(cvPixelBuffer: pixelBuffer)
            .transformed(by: preferredTransform)
        return context.createCGImage(image, from: image.extent)
    }

    /// Downscaled frame for result lists and tuning previews.
    static func thumbnail(
        from pixelBuffer: CVPixelBuffer,
        preferredTransform: CGAffineTransform = .identity,
        maxWidth: CGFloat = 480
    ) -> CGImage? {
        let image = CIImage(cvPixelBuffer: pixelBuffer)
            .transformed(by: preferredTransform)
        let width = image.extent.width
        guard width > 0 else { return nil }
        let scale = min(1, maxWidth / width)
        let scaled = image.transformed(
            by: CGAffineTransform(scaleX: scale, y: scale)
        )
        return context.createCGImage(scaled, from: scaled.extent)
    }

    static func jpegData(
        from pixelBuffer: CVPixelBuffer,
        preferredTransform: CGAffineTransform = .identity,
        quality: CGFloat = 0.9
    ) -> Data? {
        guard let cgImage = cgImage(
            from: pixelBuffer,
            preferredTransform: preferredTransform
        ) else {
            return nil
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data, "public.jpeg" as CFString, 1, nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(
            destination,
            cgImage,
            [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
