import CNCCore
import CoreGraphics
import Foundation
import ImageIO

/// Reads a picture file into the grayscale bitmap the tracer works on.
enum StudioImage {
    /// Tracing follows shapes, not detail, so a small copy is enough and stays quick.
    static let longestSidePx = 480

    static func gray(from data: Data) -> GrayImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: longestSidePx,
            // Photos from a phone are stored sideways with a note saying which way is up.
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return gray(from: image)
    }

    static func gray(from image: CGImage) -> GrayImage? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        // Transparent parts of a logo count as paper.
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(bounds)
        context.draw(image, in: bounds)
        guard let base = context.data else { return nil }

        // The bitmap's first row in memory is the top of the picture.
        let stride = context.bytesPerRow
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        var pixels = [UInt8](repeating: 255, count: width * height)
        for row in 0..<height {
            for column in 0..<width {
                pixels[row * width + column] = bytes[row * stride + column]
            }
        }
        return GrayImage(width: width, height: height, pixels: pixels)
    }
}
