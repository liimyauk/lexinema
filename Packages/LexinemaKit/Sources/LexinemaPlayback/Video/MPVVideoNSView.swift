import AppKit

/// AppKit `NSView` hosting an `MPVVideoLayer` with Retina backing-scale sync,
/// `VideoFit` layout sizing, and optional window-drag forwarding.
public final class MPVVideoNSView: NSView {
    public let videoLayer = MPVVideoLayer()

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

    private func setup() {
        wantsLayer = true
        let rootLayer = CALayer()
        rootLayer.backgroundColor = CGColor(red: 0, green: 0, blue: 0, alpha: 1)
        rootLayer.masksToBounds = true
        self.layer = rootLayer
        rootLayer.addSublayer(videoLayer)
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        videoLayer.contentsScale = scale
        needsLayout = true
    }

    public override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer.frame = videoFit.layerFrame(in: bounds, videoAspectRatio: videoAspectRatio)
        CATransaction.commit()
    }

    public override func mouseDown(with event: NSEvent) {
        if let onMouseDownDrag {
            onMouseDownDrag(event)
        } else {
            window?.performDrag(with: event)
        }
    }
}
