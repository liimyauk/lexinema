import CoreGraphics
import Foundation

/// Error thrown when raw RGBA8888 frame bytes cannot be converted to a `CGImage`.
public struct FrameDecodeError: Error, Sendable, CustomStringConvertible {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

/// Decodes tightly packed RGBA8888 pixel bytes into a `CGImage`
/// (port of `lib/playback/raw_frame_decoder.dart`).
public enum RawFrameDecoder {
    private static let sRGBColorSpace: CGColorSpace =
        CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    private static let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
        .union(.byteOrder32Big)

    public static func decodeRGBA(_ rgba: Data, width: Int, height: Int) throws -> CGImage {
        guard width > 0, height > 0 else {
            throw FrameDecodeError("Failed to decode trickplay image: invalid size \(width)x\(height)")
        }
        let expectedBytes = width * height * 4
        guard rgba.count >= expectedBytes else {
            throw FrameDecodeError("Failed to decode trickplay image: buffer too small (\(rgba.count) < \(expectedBytes))")
        }

        let trimmed = rgba.count == expectedBytes ? rgba : rgba.prefix(expectedBytes)
        guard let provider = CGDataProvider(data: trimmed as CFData) else {
            throw FrameDecodeError("Failed to decode trickplay image: could not create CGDataProvider")
        }

        guard let image = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: sRGBColorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        ) else {
            throw FrameDecodeError("Failed to decode trickplay image: CGImage creation failed")
        }
        return image
    }
}
