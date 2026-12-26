import AppKit

/// AppKit `NSView` hosting an `MPVVideoLayer` with Retina backing-scale sync,
/// `VideoFit` layout sizing, window occlusion tracking, and optional window-drag forwarding.
public final class MPVVideoNSView: NSView {
    public let videoLayer = MPVVideoLayer()
    private nonisolated(unsafe) var occlusionObserver: NSObjectProtocol?

    public var videoFit: VideoFit = .contain {
        didSet {
            if oldValue != videoFit { needsLayout = true }
        }
    }

    public var videoAspectRatio: Double = 0 {
        didSet {
            if oldValue != videoAspectRatio { needsLayout = true }
        }
    }

    /// Invoked on primary mouse-down to let the host window initiate dragging.
    public var onMouseDownDrag: ((NSEvent) -> Void)?

    public weak var engine: MPVPlayerEngine? {
        didSet {
            if oldValue !== engine {
                videoLayer.attach(engine: engine)
            }
        }
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    deinit {
        if let observer = occlusionObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private func setup() {
        wantsLayer = true
        let rootLayer = CALayer()
        rootLayer.backgroundColor = CGColor(red: 0, green: 0, blue: 0, alpha: 1)
        rootLayer.masksToBounds = true
        self.layer = rootLayer
        // Initialize backing scale before the first frame to avoid FBO recreation.
        let initialScale = NSScreen.main?.backingScaleFactor ?? 2.0
        videoLayer.contentsScale = initialScale
        videoLayer.updateBackingPixelSize(bounds: bounds, scale: initialScale)
        rootLayer.addSublayer(videoLayer)
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let observer = occlusionObserver {
            NotificationCenter.default.removeObserver(observer)
            occlusionObserver = nil
        }
        guard let window else {
            videoLayer.setOccluded(true)
            return
        }
        videoLayer.setOccluded(!window.occlusionState.contains(.visible))
        let scale = window.backingScaleFactor
        videoLayer.contentsScale = scale
        videoLayer.updateBackingPixelSize(bounds: videoLayer.bounds, scale: scale)

        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification,
            object: window,
            queue: .main
        ) { [weak self] note in
            guard let win = note.object as? NSWindow else { return }
            MainActor.assumeIsolated {
                self?.videoLayer.setOccluded(!win.occlusionState.contains(.visible))
            }
        }
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        videoLayer.contentsScale = scale
        videoLayer.updateBackingPixelSize(bounds: videoLayer.bounds, scale: scale)
        needsLayout = true
    }

    public override func layout() {
        super.layout()
        let targetFrame = videoFit.layerFrame(in: bounds, videoAspectRatio: videoAspectRatio)
        let scale = window?.backingScaleFactor ?? videoLayer.contentsScale
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer.frame = targetFrame
        CATransaction.commit()
        videoLayer.updateBackingPixelSize(bounds: targetFrame, scale: scale)
    }

    public override func mouseDown(with event: NSEvent) {
        if let onMouseDownDrag {
            onMouseDownDrag(event)
        } else {
            window?.performDrag(with: event)
        }
    }
}
