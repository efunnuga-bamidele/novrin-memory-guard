import CoreGraphics
import Foundation
import QuickLookThumbnailing

/// The previews that similar photos are compared by; meant for `CareDependencies.thumbnail`.
public enum PictureThumbnail {
    /// A picture as 9 x 8 grey bytes, row by row from the top; nil when macOS has no preview of it.
    public static func grey(_ path: String) async -> [UInt8]? {
        let request = QLThumbnailGenerator.Request(fileAt: URL(fileURLWithPath: path), size: CGSize(width: 128, height: 128), scale: 1,
                                                   representationTypes: .thumbnail)
        guard let preview = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) else { return nil }
        return grey(preview.cgImage)
    }

    static func grey(_ image: CGImage) -> [UInt8]? {
        let width = 9, height = 8
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let isDrawn = pixels.withUnsafeMutableBytes { bytes in
            guard let canvas = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            canvas.interpolationQuality = .high
            canvas.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard isDrawn else { return nil }
        return stride(from: 0, to: pixels.count, by: 4).map { at in
            UInt8((0.299 * Double(pixels[at]) + 0.587 * Double(pixels[at + 1]) + 0.114 * Double(pixels[at + 2])).rounded())
        }
    }
}
