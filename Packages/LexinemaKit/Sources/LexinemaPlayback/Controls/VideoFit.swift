import CoreGraphics
import Foundation

/// Video aspect-ratio scaling mode (port of `lib/playback/video_fit.dart` with 16:9 / 4:3 presets).
public enum VideoFit: String, Sendable, CaseIterable, Equatable {
    case contain
    case cover
    case fill
    case ratio16x9
    case ratio4x3

    /// Wire identifier (`stretch` alias accepted when decoding).
    public var wire: String { rawValue }

    public static func fromWire(_ wire: String?) -> VideoFit {
        switch wire {
        case "cover": return .cover
        case "fill", "stretch": return .fill
        case "ratio16x9", "16:9": return .ratio16x9
        case "ratio4x3", "4:3": return .ratio4x3
        default: return .contain
        }
    }

    /// Computes the frame rect inside `bounds` for a given source `videoAspectRatio` (`width / height`).
    public func layerFrame(in bounds: CGRect, videoAspectRatio: Double) -> CGRect {
        guard bounds.width > 0, bounds.height > 0 else { return .zero }
        switch self {
        case .fill:
            return bounds
        case .contain:
            guard videoAspectRatio > 0 else { return bounds }
            return Self.aspectFit(bounds: bounds, aspect: videoAspectRatio)
        case .cover:
            guard videoAspectRatio > 0 else { return bounds }
            return Self.aspectFill(bounds: bounds, aspect: videoAspectRatio)
        case .ratio16x9:
            return Self.aspectFit(bounds: bounds, aspect: 16.0 / 9.0)
        case .ratio4x3:
            return Self.aspectFit(bounds: bounds, aspect: 4.0 / 3.0)
        }
    }

    private static func aspectFit(bounds: CGRect, aspect: Double) -> CGRect {
        let containerAspect = Double(bounds.width / bounds.height)
        if containerAspect > aspect {
            let h = bounds.height
            let w = h * CGFloat(aspect)
            return CGRect(x: bounds.midX - w / 2, y: bounds.minY, width: w, height: h)
        } else {
            let w = bounds.width
            let h = w / CGFloat(aspect)
            return CGRect(x: bounds.minX, y: bounds.midY - h / 2, width: w, height: h)
        }
    }

    private static func aspectFill(bounds: CGRect, aspect: Double) -> CGRect {
        let containerAspect = Double(bounds.width / bounds.height)
        if containerAspect > aspect {
            let w = bounds.width
            let h = w / CGFloat(aspect)
            return CGRect(x: bounds.minX, y: bounds.midY - h / 2, width: w, height: h)
        } else {
            let h = bounds.height
            let w = h * CGFloat(aspect)
            return CGRect(x: bounds.midX - w / 2, y: bounds.minY, width: w, height: h)
        }
    }
}
