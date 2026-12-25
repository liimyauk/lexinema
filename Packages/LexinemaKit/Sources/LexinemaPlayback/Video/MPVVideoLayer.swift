import AppKit
import CLibMPV
import CoreFoundation
import OpenGL.GL3
import QuartzCore

/// C-compatible OpenGL proc loader backed by macOS's `com.apple.opengl` framework bundle.
private func lexinemaGetOpenGLProcAddress(
    _ ctx: UnsafeMutableRawPointer?,
    _ name: UnsafePointer<CChar>?
) -> UnsafeMutableRawPointer? {
    guard let name else { return nil }
    guard let symbol = CFStringCreateWithCString(kCFAllocatorDefault, name, kCFStringEncodingASCII),
          let bundle = CFBundleGetBundleWithIdentifier("com.apple.opengl" as CFString) else {
        return nil
    }
    return CFBundleGetFunctionPointerForName(bundle, symbol)
}

/// Weak wrapper passed to `mpv_render_context_set_update_callback` to avoid retain cycles / UAF.
private final class MPVLayerCallbackBox: @unchecked Sendable {
    weak var layer: MPVVideoLayer?
    private let lock = NSLock()
    private var active = true

    init(layer: MPVVideoLayer) {
        self.layer = layer
    }

    func invalidate() {
        lock.lock()
        active = false
        layer = nil
        lock.unlock()
    }

    func notifyFrameReady() {
        lock.lock()
        let target = active ? layer : nil
        lock.unlock()
        guard let target else { return }
        DispatchQueue.main.async { [weak target] in
            target?.setNeedsDisplay()
        }
    }

    func teardown() {
        lock.lock()
        let target = active ? layer : nil
        lock.unlock()
        target?.freeRenderContextIfNeeded()
    }
}

private func lexinemaMPVUpdateCallback(_ ctx: UnsafeMutableRawPointer?) {
    guard let ctx else { return }
    let box = Unmanaged<MPVLayerCallbackBox>.fromOpaque(ctx).takeUnretainedValue()
    box.notifyFrameReady()
}

/// macOS `CAOpenGLLayer` rendering `MPVPlayerEngine` via `mpv_render_context` (OpenGL + VideoToolbox + EDR).
///
/// Teardown safety:
/// - `detach()` and `releaseCGLContext(_:)` strictly lock the CGL context, make it current,
///   unregister the update callback, and call `mpv_render_context_free` before `mpv_terminate_destroy`.
/// - The update callback references a `MPVLayerCallbackBox` retained separately and invalidated
///   prior to freeing the render context.
@available(macOS, introduced: 10.14)
open class MPVVideoLayer: CAOpenGLLayer {
    private let stateLock = NSLock()
    private weak var engine: MPVPlayerEngine?
    private var renderContext: OpaquePointer?
    private var cglContext: CGLContextObj?
    private var callbackBox: MPVLayerCallbackBox?
    private var callbackPointer: UnsafeMutableRawPointer?

    public override init() {
        super.init()
        configureDefaults()
    }

    public override init(layer: Any) {
        super.init(layer: layer)
        configureDefaults()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureDefaults()
    }

    deinit {
        detach()
        let leftover = stateLock.withLock { () -> CGLContextObj? in
            let old = self.cglContext
            self.cglContext = nil
            return old
        }
        if let leftover {
            CGLReleaseContext(leftover)
        }
    }

    private func configureDefaults() {
        isAsynchronous = false
        needsDisplayOnBoundsChange = true
        isOpaque = true
        backgroundColor = CGColor(red: 0, green: 0, blue: 0, alpha: 1)
        wantsExtendedDynamicRangeContent = true
    }

    /// Attaches an `MPVPlayerEngine` to this layer. If the CGL context already exists,
    /// the render context is created immediately.
    public func attach(engine: MPVPlayerEngine?) {
        let previous = stateLock.withLock { () -> MPVPlayerEngine? in
            let old = self.engine
            self.engine = engine
            return old
        }
        if previous !== engine {
            freeRenderContextIfNeeded()
        }
        if let engine {
            let weakBox = MPVLayerCallbackBox(layer: self)
            engine.setRenderContextTeardown {
                weakBox.teardown()
            }
            let ctx = stateLock.withLock { self.cglContext }
            if let ctx {
                setupRenderContext(in: ctx, for: engine)
            }
        }
    }

    /// Detaches from the engine and synchronously frees the OpenGL render context.
    public func detach() {
        let oldEngine = stateLock.withLock { () -> MPVPlayerEngine? in
            let e = self.engine
            self.engine = nil
            return e
        }
        freeRenderContextIfNeeded()
        oldEngine?.clearRenderContextReference()
    }

    // MARK: - CAOpenGLLayer Overrides

    open override func copyCGLPixelFormat(forDisplayMask mask: UInt32) -> CGLPixelFormatObj {
        let attrs: [CGLPixelFormatAttribute] = [
            kCGLPFAAccelerated,
            kCGLPFAAllowOfflineRenderers,
            kCGLPFADoubleBuffer,
            kCGLPFAOpenGLProfile,
            CGLPixelFormatAttribute(kCGLOGLPVersion_3_2_Core.rawValue),
            CGLPixelFormatAttribute(0),
        ]
        var pixelFormat: CGLPixelFormatObj?
        var numPixelFormats: GLint = 0
        attrs.withUnsafeBufferPointer { buf in
            _ = CGLChoosePixelFormat(buf.baseAddress!, &pixelFormat, &numPixelFormats)
        }
        if let pixelFormat {
            return pixelFormat
        }
        return super.copyCGLPixelFormat(forDisplayMask: mask)
    }

    open override func copyCGLContext(forPixelFormat pf: CGLPixelFormatObj) -> CGLContextObj {
        let ctx = super.copyCGLContext(forPixelFormat: pf)
        CGLRetainContext(ctx)
        let previous = stateLock.withLock { () -> CGLContextObj? in
            let old = self.cglContext
            self.cglContext = ctx
            return old
        }
        if let previous {
            CGLReleaseContext(previous)
        }
        if let engine = stateLock.withLock({ self.engine }) {
            setupRenderContext(in: ctx, for: engine)
        }
        return ctx
    }

    open override func releaseCGLContext(_ ctx: CGLContextObj) {
        freeRenderContextIfNeeded(expectedContext: ctx)
        let released = stateLock.withLock { () -> CGLContextObj? in
            guard self.cglContext == ctx else { return nil }
            self.cglContext = nil
            return ctx
        }
        if let released {
            CGLReleaseContext(released)
        }
        super.releaseCGLContext(ctx)
    }

    open override func canDraw(
        inCGLContext ctx: CGLContextObj,
        pixelFormat pf: CGLPixelFormatObj,
        forLayerTime t: CFTimeInterval,
        displayTime ts: UnsafePointer<CVTimeStamp>?
    ) -> Bool {
        let hasRender = stateLock.withLock { renderContext != nil }
        return hasRender && super.canDraw(inCGLContext: ctx, pixelFormat: pf, forLayerTime: t, displayTime: ts)
    }

    open override func draw(
        inCGLContext ctx: CGLContextObj,
        pixelFormat pf: CGLPixelFormatObj,
        forLayerTime t: CFTimeInterval,
        displayTime ts: UnsafePointer<CVTimeStamp>?
    ) {
        guard let renderCtx = stateLock.withLock({ renderContext }) else {
            glClearColor(0, 0, 0, 1)
            glClear(GLbitfield(GL_COLOR_BUFFER_BIT))
            super.draw(inCGLContext: ctx, pixelFormat: pf, forLayerTime: t, displayTime: ts)
            return
        }

        var fbo: GLint = 0
        glGetIntegerv(GLenum(GL_DRAW_FRAMEBUFFER_BINDING), &fbo)

        let scale = max(1.0, contentsScale)
        let width = max(1, Int32((bounds.width * scale).rounded()))
        let height = max(1, Int32((bounds.height * scale).rounded()))

        var glFBO = mpv_opengl_fbo(
            fbo: fbo,
            w: width,
            h: height,
            internal_format: 0
        )
        var flipY: Int32 = 1

        withUnsafeMutablePointer(to: &glFBO) { fboPtr in
            withUnsafeMutablePointer(to: &flipY) { flipPtr in
                var params: [mpv_render_param] = [
                    mpv_render_param(type: MPV_RENDER_PARAM_OPENGL_FBO, data: fboPtr),
                    mpv_render_param(type: MPV_RENDER_PARAM_FLIP_Y, data: flipPtr),
                    mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil),
                ]
                params.withUnsafeMutableBufferPointer { buf in
                    _ = mpv_render_context_render(renderCtx, buf.baseAddress)
                }
            }
        }

        super.draw(inCGLContext: ctx, pixelFormat: pf, forLayerTime: t, displayTime: ts)
        mpv_render_context_report_swap(renderCtx)
    }

    // MARK: - Render Context Lifecycle

    private func setupRenderContext(in ctx: CGLContextObj, for engine: MPVPlayerEngine) {
        CGLLockContext(ctx)
        let prevCtx = CGLGetCurrentContext()
        CGLSetCurrentContext(ctx)
        defer {
            CGLSetCurrentContext(prevCtx)
            CGLUnlockContext(ctx)
        }

        let alreadyCreated = stateLock.withLock { renderContext != nil }
        if alreadyCreated { return }

        guard let renderCtx = try? engine.makeRenderContext(
            getProcAddress: lexinemaGetOpenGLProcAddress,
            context: nil
        ) else {
            return
        }

        let box = MPVLayerCallbackBox(layer: self)
        let ptr = Unmanaged.passRetained(box).toOpaque()
        mpv_render_context_set_update_callback(renderCtx, lexinemaMPVUpdateCallback, ptr)

        stateLock.withLock {
            self.renderContext = renderCtx
            self.callbackBox = box
            self.callbackPointer = ptr
        }
    }

    fileprivate func freeRenderContextIfNeeded(expectedContext: CGLContextObj? = nil) {
        let (renderCtx, box, ptr, ctx, ownerEngine) = stateLock.withLock {
            () -> (OpaquePointer?, MPVLayerCallbackBox?, UnsafeMutableRawPointer?, CGLContextObj?, MPVPlayerEngine?) in
            let r = self.renderContext
            let b = self.callbackBox
            let p = self.callbackPointer
            let c = expectedContext ?? self.cglContext
            if let c {
                // Retain while locked so a concurrent releaseCGLContext cannot destroy `c`
                // before CGLLockContext(c) executes below.
                CGLRetainContext(c)
            }
            let e = self.engine
            self.renderContext = nil
            self.callbackBox = nil
            self.callbackPointer = nil
            return (r, b, p, c, e)
        }
        defer {
            if let ctx {
                CGLReleaseContext(ctx)
            }
        }

        box?.invalidate()
        guard let renderCtx else {
            if let ptr {
                Unmanaged<MPVLayerCallbackBox>.fromOpaque(ptr).release()
            }
            return
        }

        if let ctx {
            CGLLockContext(ctx)
            let prevCtx = CGLGetCurrentContext()
            CGLSetCurrentContext(ctx)
            mpv_render_context_set_update_callback(renderCtx, nil, nil)
            mpv_render_context_free(renderCtx)
            CGLSetCurrentContext(prevCtx)
            CGLUnlockContext(ctx)
        } else {
            mpv_render_context_set_update_callback(renderCtx, nil, nil)
            mpv_render_context_free(renderCtx)
        }

        if let ptr {
            Unmanaged<MPVLayerCallbackBox>.fromOpaque(ptr).release()
        }
        ownerEngine?.clearRenderContextReference()
    }
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
