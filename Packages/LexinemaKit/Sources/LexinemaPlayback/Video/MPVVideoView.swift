import AppKit
import SwiftUI

/// SwiftUI view wrapping `MPVVideoNSView` / `MPVVideoLayer`.
public struct MPVVideoView: NSViewRepresentable {
    public let engine: MPVPlayerEngine
    public var videoFit: VideoFit
    public var videoAspectRatio: Double
    public var onMouseDownDrag: ((NSEvent) -> Void)?

    public init(
        engine: MPVPlayerEngine,
        videoFit: VideoFit = .contain,
        videoAspectRatio: Double = 0,
        onMouseDownDrag: ((NSEvent) -> Void)? = nil
    ) {
        self.engine = engine
        self.videoFit = videoFit
        self.videoAspectRatio = videoAspectRatio
        self.onMouseDownDrag = onMouseDownDrag
    }

    public func makeNSView(context: Context) -> MPVVideoNSView {
        let view = MPVVideoNSView()
        view.videoFit = videoFit
        view.videoAspectRatio = videoAspectRatio
        view.onMouseDownDrag = onMouseDownDrag
        view.engine = engine
        return view
    }

    public func updateNSView(_ nsView: MPVVideoNSView, context: Context) {
        nsView.videoFit = videoFit
        nsView.videoAspectRatio = videoAspectRatio
        nsView.onMouseDownDrag = onMouseDownDrag
        if nsView.engine !== engine {
            nsView.engine = engine
        }
    }

    public static func dismantleNSView(_ nsView: MPVVideoNSView, coordinator: ()) {
        nsView.videoLayer.detach()
    }
}
