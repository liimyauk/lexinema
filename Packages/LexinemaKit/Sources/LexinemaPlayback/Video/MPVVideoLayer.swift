import AppKit
import CLibMPV
import CoreFoundation
import OpenGL.GL3
import os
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

/// Weak `Sendable` reference wrapper for `MPVVideoLayer` (an ObjC `CAOpenGLLayer` subclass).
private final class MPVWeakLayerRef: @unchecked Sendable {
    weak var layer: MPVVideoLayer?
    init(_ layer: MPVVideoLayer?) {
        self.layer = layer
    }
}

/// Strong `Sendable` reference wrapper for short-lived lock-free handoffs.
private final class MPVStrongLayerRef: @unchecked Sendable {
    let layer: MPVVideoLayer
    init(_ layer: MPVVideoLayer) {
        self.layer = layer
    }
}

/// Weak wrapper passed to `mpv_render_context_set_update_callback` to avoid retain cycles / UAF,
/// with single-flight coalescing onto the layer's dedicated high-priority `renderQueue`.
private final class MPVLayerCallbackBox: @unchecked Sendable {
    private struct State: @unchecked Sendable {
        weak var layer: MPVVideoLayer?
        var active = true
        var running = false
        var needsAnother = false
    }

    private let state: OSAllocatedUnfairLock<State>

    init(layer: MPVVideoLayer) {
        self.state = OSAllocatedUnfairLock(initialState: State(layer: layer))
    }

    func invalidate() {
        state.withLock { st in
            st.active = false
            st.layer = nil
            st.needsAnother = false
        }
    }

    func notifyFrameReady() {
        let targetRef: MPVStrongLayerRef? = state.withLock { st in
            guard st.active, let layer = st.layer else { return nil }
            if st.running {
                st.needsAnother = true
                return nil
            }
            st.running = true
            st.needsAnother = false
            return MPVStrongLayerRef(layer)
        }
        guard let targetRef else { return }
        let weakTarget = MPVWeakLayerRef(targetRef.layer)

        targetRef.layer.renderQueue.async { [weak self, weakTarget] in
            guard let self, let target = weakTarget.layer else { return }
            while true {
                target.processPendingUpdate()
                let keepGoing = self.state.withLock { st -> Bool in
                    if st.active && st.needsAnother {
                        st.needsAnother = false
                        return true
                    }
                    st.running = false
                    return false
                }
                if !keepGoing { break }
            }
        }
    }

    func teardown() {
        let targetRef: MPVStrongLayerRef? = state.withLock { st in
            guard st.active, let layer = st.layer else { return nil }
            return MPVStrongLayerRef(layer)
        }
        targetRef?.layer.freeRenderContextIfNeeded()
    }
}

private func lexinemaMPVUpdateCallback(_ ctx: UnsafeMutableRawPointer?) {
    guard let ctx else { return }
    let box = Unmanaged<MPVLayerCallbackBox>.fromOpaque(ctx).takeUnretainedValue()
    box.notifyFrameReady()
}

/// macOS `CAOpenGLLayer` rendering `MPVPlayerEngine` via `mpv_render_context` (OpenGL + VideoToolbox + EDR).
///
/// Concurrency & teardown safety:
/// - Strict total lock ordering everywhere: `CGLLockContext` -> `renderContextLock` -> `stateLock`.
/// - `renderContextLock` serializes every `mpv_render_context_*` call (`update`, `render`, `report_swap`,
///   and `free`) so `detach()` / `releaseCGLContext(_:)` never need to call `renderQueue.sync {}` on the
///   main thread, eliminating any AB-BA deadlock with CoreAnimation's main-thread transaction lock.
/// - When occluded/minimized, `processPendingUpdate()` skips `self.display()` (which CA would suppress)
///   and invokes `mpv_render_context_render(SKIP_RENDERING=1)` + `report_swap` directly on `renderQueue`.
/// - `backingPixelSize` and `isOccluded` are snapshot under `stateLock`; `draw()` never reads
///   `CALayer.bounds` or `contentsScale` cross-thread.
@available(macOS, introduced: 10.14)
open class MPVVideoLayer: CAOpenGLLayer {
    fileprivate let renderQueue = DispatchQueue(
        label: "lexinema.playback.mpv.render",
        qos: .userInteractive
    )

    private let renderContextLock = NSLock()
    private let stateLock = NSLock()
    private weak var engine: MPVPlayerEngine?
    private var renderContext: OpaquePointer?
    private var cglContext: CGLContextObj?
    private var callbackBox: MPVLayerCallbackBox?
    private var callbackPointer: UnsafeMutableRawPointer?
    private var backingPixelSize: (width: Int32, height: Int32) = (1, 1)
    private var isOccluded = false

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

    /// Updates the thread-safe backing pixel dimensions snapshot from the main thread.
    public func updateBackingPixelSize(bounds: CGRect, scale: CGFloat) {
        let safeScale = max(1.0, scale)
        let w = max(1, Int32((bounds.width * safeScale).rounded()))
        let h = max(1, Int32((bounds.height * safeScale).rounded()))
        stateLock.withLock {
            backingPixelSize = (w, h)
        }
    }

    /// Updates window visibility/occlusion state. When occluded, `processPendingUpdate()` skips
    /// `self.display()` and directly issues `MPV_RENDER_PARAM_SKIP_RENDERING = 1` + `report_swap`.
    public func setOccluded(_ occluded: Bool) {
        stateLock.withLock {
            isOccluded = occluded
        }
    }

    /// Dynamically switches EDR and colorspace between SDR and HDR once stream metadata is known.
    public func updateColorProfile(isHDR: Bool) {
        let weakSelf = MPVWeakLayerRef(self)
        let apply: @MainActor @Sendable () -> Void = {
            guard let self = weakSelf.layer else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.wantsExtendedDynamicRangeContent = isHDR
            if isHDR {
                self.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
                    ?? CGColorSpace(name: CGColorSpace.displayP3)
            } else {
                self.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
            }
            CATransaction.commit()
        }
        if Thread.isMainThread {
            MainActor.assumeIsolated(apply)
        } else {
            DispatchQueue.main.async(execute: apply)
        }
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

    // MARK: - Dedicated Render Queue Update

    fileprivate func processPendingUpdate() {
        let ctx = stateLock.withLock { () -> CGLContextObj? in
            guard let c = cglContext else { return nil }
            CGLRetainContext(c)
            return c
        }
        guard let ctx else { return }
        defer { CGLReleaseContext(ctx) }

        var shouldDisplay = false

        // Lock order: CGLLockContext -> renderContextLock -> stateLock
        CGLLockContext(ctx)
        let prevCtx = CGLGetCurrentContext()
        CGLSetCurrentContext(ctx)
        renderContextLock.withLock {
            let (renderCtx, occluded) = stateLock.withLock { (renderContext, isOccluded) }
            guard let renderCtx else { return }
            let flags = mpv_render_context_update(renderCtx)
            guard (flags & UInt64(MPV_RENDER_UPDATE_FRAME.rawValue)) != 0 else { return }
            if occluded {
                // CA suppresses `display()` for occluded/minimized windows; advance mpv's frame
                // clock directly with SKIP_RENDERING=1 and zero GPU work.
                var skipRendering: Int32 = 1
                withUnsafeMutablePointer(to: &skipRendering) { skipPtr in
                    var params = (
                        mpv_render_param(type: MPV_RENDER_PARAM_SKIP_RENDERING, data: skipPtr),
                        mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil)
                    )
                    withUnsafeMutablePointer(to: &params) { tuplePtr in
                        tuplePtr.withMemoryRebound(to: mpv_render_param.self, capacity: 2) { bufPtr in
                            _ = mpv_render_context_render(renderCtx, bufPtr)
                        }
                    }
                }
                mpv_render_context_report_swap(renderCtx)
            } else {
                shouldDisplay = true
            }
        }
        CGLSetCurrentContext(prevCtx)
        CGLUnlockContext(ctx)

        // Invoke CoreAnimation display() outside ALL our locks to prevent AB-BA deadlock.
        if shouldDisplay {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.display()
            CATransaction.commit()
        }
    }

    // MARK: - CAOpenGLLayer Overrides

    open override func copyCGLPixelFormat(forDisplayMask mask: UInt32) -> CGLPixelFormatObj {
        let attrs: [CGLPixelFormatAttribute] = [
            kCGLPFAAccelerated,
            kCGLPFAAllowOfflineRenderers,
            kCGLPFASupportsAutomaticGraphicsSwitching,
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
        if Thread.isMainThread {
            updateBackingPixelSize(bounds: bounds, scale: contentsScale)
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
        // CoreAnimation already holds CGLLockContext(ctx); preserve order CGLLockContext -> renderContextLock -> stateLock.
        var didRender = false
        var wasOccluded = false
        renderContextLock.withLock {
            let (renderCtx, pixelSize, occluded) = stateLock.withLock {
                (renderContext, backingPixelSize, isOccluded)
            }
            wasOccluded = occluded
            guard let renderCtx else {
                glClearColor(0, 0, 0, 1)
                glClear(GLbitfield(GL_COLOR_BUFFER_BIT))
                return
            }

            var fbo: GLint = 0
            glGetIntegerv(GLenum(GL_DRAW_FRAMEBUFFER_BINDING), &fbo)

            var glFBO = mpv_opengl_fbo(
                fbo: fbo,
                w: pixelSize.width,
                h: pixelSize.height,
                internal_format: 0
            )
            var flipY: Int32 = 1
            var skipRendering: Int32 = occluded ? 1 : 0

            withUnsafeMutablePointer(to: &glFBO) { fboPtr in
                withUnsafeMutablePointer(to: &flipY) { flipPtr in
                    withUnsafeMutablePointer(to: &skipRendering) { skipPtr in
                        var params = (
                            mpv_render_param(type: MPV_RENDER_PARAM_OPENGL_FBO, data: fboPtr),
                            mpv_render_param(type: MPV_RENDER_PARAM_FLIP_Y, data: flipPtr),
                            mpv_render_param(type: MPV_RENDER_PARAM_SKIP_RENDERING, data: skipPtr),
                            mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil)
                        )
                        withUnsafeMutablePointer(to: &params) { tuplePtr in
                            tuplePtr.withMemoryRebound(to: mpv_render_param.self, capacity: 4) { bufPtr in
                                _ = mpv_render_context_render(renderCtx, bufPtr)
                            }
                        }
                    }
                }
            }
            mpv_render_context_report_swap(renderCtx)
            didRender = true
        }

        if !didRender || !wasOccluded {
            super.draw(inCGLContext: ctx, pixelFormat: pf, forLayerTime: t, displayTime: ts)
        }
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

        renderContextLock.withLock {
            let alreadyCreated = stateLock.withLock { renderContext != nil }
            if alreadyCreated { return }

            guard let renderCtx = try? engine.makeRenderContext(
                getProcAddress: lexinemaGetOpenGLProcAddress,
                context: nil,
                advancedControl: true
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
    }

    fileprivate func freeRenderContextIfNeeded(expectedContext: CGLContextObj? = nil) {
        // Invalidate the callback box first so no new frames are queued onto renderQueue.
        // We intentionally do NOT call `renderQueue.sync {}` here because renderQueue may
        // concurrently be inside `self.display()` waiting on CoreAnimation's main-thread lock.
        // Instead, `renderContextLock` (always ordered under `CGLLockContext`) strictly serializes
        // destruction against every `mpv_render_context_*` call.
        let (ctx, existingBox, ownerEngine) = stateLock.withLock {
            () -> (CGLContextObj?, MPVLayerCallbackBox?, MPVPlayerEngine?) in
            let c = expectedContext ?? self.cglContext
            if let c {
                CGLRetainContext(c)
            }
            return (c, self.callbackBox, self.engine)
        }
        defer {
            if let ctx {
                CGLReleaseContext(ctx)
            }
        }
        existingBox?.invalidate()

        var ptrToRelease: UnsafeMutableRawPointer?
        let releaseAndFreeLocked = {
            let (renderCtx, box, ptr) = self.stateLock.withLock {
                () -> (OpaquePointer?, MPVLayerCallbackBox?, UnsafeMutableRawPointer?) in
                let r = self.renderContext
                let b = self.callbackBox
                let p = self.callbackPointer
                self.renderContext = nil
                self.callbackBox = nil
                self.callbackPointer = nil
                return (r, b, p)
            }
            box?.invalidate()
            if let renderCtx {
                mpv_render_context_set_update_callback(renderCtx, nil, nil)
                mpv_render_context_free(renderCtx)
            }
            ptrToRelease = ptr
        }

        if let ctx {
            CGLLockContext(ctx)
            let prevCtx = CGLGetCurrentContext()
            CGLSetCurrentContext(ctx)
            renderContextLock.withLock(releaseAndFreeLocked)
            CGLSetCurrentContext(prevCtx)
            CGLUnlockContext(ctx)
        } else {
            renderContextLock.withLock(releaseAndFreeLocked)
        }

        if let ptrToRelease {
            Unmanaged<MPVLayerCallbackBox>.fromOpaque(ptrToRelease).release()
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
