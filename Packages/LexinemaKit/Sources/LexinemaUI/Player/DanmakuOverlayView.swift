import AppKit
import CoreGraphics
import CoreText
import LexinemaDanmaku
import Observation
import SwiftUI

/// Pure live-window danmaku state machine decoupled from SwiftUI views
/// so windowing, seek rebuilds, expiry, and lane allocation are 100% unit-testable.
///
/// Uses Wave 1's monotonic `DanmakuCursor` and incremental lane release timestamps
/// so advancing playback is `O(newly due comments + lanes)` instead of rescanning.
@Observable
@MainActor
public final class DanmakuOverlayController {
    public static let seekResetMs = 2500
    public static let maxLiveCount = 80
    private static let scrollGuardFraction = 0.55

    @ObservationIgnored public private(set) var session: DanmakuSession
    @ObservationIgnored public private(set) var live: [LiveDanmaku] = []
    @ObservationIgnored public private(set) var lastPositionMs: Int = 0

    /// Flips only when `live` transitions between empty and non-empty (gates 120Hz animation loop).
    public private(set) var hasLiveComments: Bool = false
    /// Flips only when the session transitions between empty and non-empty.
    public private(set) var hasComments: Bool = false

    @ObservationIgnored private var cursor = DanmakuCursor()
    @ObservationIgnored private var scrollReleases: [Int] = []
    @ObservationIgnored private var fixedTopReleases: [Int] = []
    @ObservationIgnored private var fixedBottomReleases: [Int] = []
    @ObservationIgnored private var currentSettings: DanmakuSettings

    // Monotonic clock interpolation anchor for jitter-free 60/120fps scrolling from 10Hz ticks.
    @ObservationIgnored private var anchorPosMs: Int = 0
    @ObservationIgnored private var anchorUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    @ObservationIgnored private var anchorSpeed: Double = 1.0
    @ObservationIgnored private var isClockFrozen: Bool = true

    public init(session: DanmakuSession = DanmakuSession(settings: DanmakuSettings(), comments: [])) {
        self.session = session
        self.currentSettings = session.settings
        self.hasComments = !session.comments.isEmpty
    }

    public var settings: DanmakuSettings { currentSettings }

    /// Updates visual-only settings (fontSize/opacity/area/speed) without rebuilding `DanmakuSession`.
    public func updateAppearance(settings: DanmakuSettings) {
        let oldSpeed = currentSettings.speed
        currentSettings = settings
        if oldSpeed != settings.speed {
            let lifetimeMs = DanmakuSession.scrollLifetimeMs(settings: settings)
            scrollReleases = DanmakuSession.scrollLaneReleaseTimes(live: live, lifetimeMs: lifetimeMs)
        }
    }

    /// Replaces the backing session (e.g. after matching, importing XML, or changing filter settings)
    /// and immediately populates comments currently active around `currentPositionMs`.
    public func replaceSession(_ next: DanmakuSession, currentPositionMs: Int) {
        session = next
        currentSettings = next.settings
        let nextHasComments = !next.comments.isEmpty
        if hasComments != nextHasComments {
            hasComments = nextHasComments
        }
        rebuildWindow(at: currentPositionMs)
    }

    public func reset() {
        live.removeAll()
        lastPositionMs = 0
        cursor = DanmakuCursor()
        scrollReleases.removeAll()
        fixedTopReleases.removeAll()
        fixedBottomReleases.removeAll()
        anchorPosMs = 0
        anchorUptime = ProcessInfo.processInfo.systemUptime
        isClockFrozen = true
        if hasLiveComments { hasLiveComments = false }
    }

    /// Synchronizes the monotonic interpolation clock against the 10Hz player timeline.
    public func syncClock(
        positionMs: Int,
        speed: Double,
        isFrozen: Bool,
        uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        let clampedPos = max(0, positionMs)
        let safeSpeed = speed > 0 ? speed : 1.0
        let predicted = interpolatedPositionMs(at: uptime)
        let drift = abs(predicted - clampedPos)
        if isClockFrozen != isFrozen || abs(anchorSpeed - safeSpeed) > 0.001 || drift > 150 || isFrozen {
            anchorPosMs = clampedPos
            anchorUptime = uptime
            anchorSpeed = safeSpeed
            isClockFrozen = isFrozen
        }
    }

    /// Smoothly interpolated playback time in ms for the current display frame.
    public func interpolatedPositionMs(at uptime: TimeInterval) -> Int {
        guard !isClockFrozen else { return anchorPosMs }
        let dt = max(0, uptime - anchorUptime)
        return max(0, anchorPosMs + Int((dt * 1000.0 * anchorSpeed).rounded()))
    }

    /// Advances the active danmaku set to `positionMs`.
    /// - Small forward deltas (`<= 2.5s`) incrementally enter comments via `DanmakuCursor`.
    /// - Large forward jumps or backward seeks rebuild the active window around `positionMs`.
    public func advance(to positionMs: Int) {
        let clampedPos = max(0, positionMs)
        let prev = lastPositionMs
        let lifetimeMs = DanmakuSession.scrollLifetimeMs(settings: currentSettings)

        if clampedPos < prev - Self.seekResetMs || clampedPos > prev + Self.seekResetMs {
            rebuildWindow(at: clampedPos)
            return
        }

        if clampedPos > prev {
            let range = cursor.advance(toMs: clampedPos, in: session)
            if !range.isEmpty {
                let comments = session.comments
                for idx in range {
                    let comment = comments[idx]
                    append(comment, nowMs: comment.timeMs, lifetimeMs: lifetimeMs)
                }
            }
        }

        lastPositionMs = clampedPos
        pruneExpired(at: clampedPos, lifetimeMs: lifetimeMs)
        syncHasLiveFlag()
    }

    /// Rebuilds the visible set cleanly after a seek or session reload.
    public func rebuildWindow(at positionMs: Int) {
        let clampedPos = max(0, positionMs)
        live.removeAll(keepingCapacity: true)
        scrollReleases.removeAll(keepingCapacity: true)
        fixedTopReleases.removeAll(keepingCapacity: true)
        fixedBottomReleases.removeAll(keepingCapacity: true)
        lastPositionMs = clampedPos
        anchorPosMs = clampedPos
        anchorUptime = ProcessInfo.processInfo.systemUptime

        let lifetimeMs = DanmakuSession.scrollLifetimeMs(settings: currentSettings)
        let windowStart = max(0, clampedPos - lifetimeMs)
        let slice = session.commentsSlice(fromMs: windowStart, toMs: clampedPos + 1)
        for comment in slice {
            let age = clampedPos - comment.timeMs
            let maxAge = comment.isScroll ? lifetimeMs : DanmakuSession.fixedLifetimeMs
            guard age >= 0 && age <= maxAge else { continue }
            append(comment, nowMs: clampedPos, lifetimeMs: lifetimeMs)
        }
        cursor.seek(to: clampedPos + 1, in: session)
        pruneExpired(at: clampedPos, lifetimeMs: lifetimeMs)
        syncHasLiveFlag()
    }

    private func append(_ comment: DanmakuComment, nowMs: Int, lifetimeMs: Int) {
        let lane: Int
        if comment.isScroll {
            lane = DanmakuSession.firstFreeLane(releaseTimes: scrollReleases, nowMs: nowMs)
            let holdMs = Int((Double(lifetimeMs) * Self.scrollGuardFraction).rounded(.up))
            updateRelease(&scrollReleases, lane: lane, releaseAt: comment.timeMs + holdMs)
        } else if comment.isBottom {
            lane = DanmakuSession.firstFreeLane(releaseTimes: fixedBottomReleases, nowMs: nowMs)
            updateRelease(&fixedBottomReleases, lane: lane, releaseAt: comment.timeMs + DanmakuSession.fixedLifetimeMs)
        } else {
            lane = DanmakuSession.firstFreeLane(releaseTimes: fixedTopReleases, nowMs: nowMs)
            updateRelease(&fixedTopReleases, lane: lane, releaseAt: comment.timeMs + DanmakuSession.fixedLifetimeMs)
        }
        live.append(LiveDanmaku(comment: comment, lane: lane, enteredAtMs: comment.timeMs))
        if live.count > Self.maxLiveCount {
            live.removeFirst(live.count - Self.maxLiveCount)
        }
    }

    private func updateRelease(_ releases: inout [Int], lane: Int, releaseAt: Int) {
        if lane >= releases.count {
            releases.append(contentsOf: repeatElement(Int.min, count: lane - releases.count + 1))
        }
        if releaseAt > releases[lane] {
            releases[lane] = releaseAt
        }
    }

    private func pruneExpired(at posMs: Int, lifetimeMs: Int) {
        guard !live.isEmpty else { return }
        live.removeAll { item in
            let age = posMs - item.enteredAtMs
            if age < 0 { return true }
            return item.comment.isScroll
                ? age > lifetimeMs
                : age > DanmakuSession.fixedLifetimeMs
        }
    }

    private func syncHasLiveFlag() {
        let next = !live.isEmpty
        if hasLiveComments != next {
            hasLiveComments = next
        }
    }
}

// MARK: - CoreText Pre-Rasterized Sprite LRU Cache

@MainActor
private final class DanmakuSpriteCache {
    struct Key: Hashable {
        let text: String
        let colorRGB: UInt32
        let fontSize: Int
        let scaleQ: Int
    }

    struct Sprite {
        let image: CGImage
        let logicalSize: CGSize
    }

    static let shared = DanmakuSpriteCache()
    private static let capacity = 256
    private static let srgbColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private static let shadowColor = CGColor(colorSpace: srgbColorSpace, components: [0, 0, 0, 0.78])
        ?? CGColor(red: 0, green: 0, blue: 0, alpha: 0.78)

    private var entries: [Key: Sprite] = [:]
    private var lruOrder: [Key] = []
    private var lastFontSize: Int = -1
    private var lastScaleQ: Int = -1
    private var cachedFont: CTFont?

    func sprite(for text: String, colorRGB: UInt32, fontSize: Int, scale: CGFloat) -> Sprite? {
        let safeScale = max(1.0, scale)
        let scaleQ = Int((safeScale * 100).rounded())
        if lastFontSize != fontSize || lastScaleQ != scaleQ {
            entries.removeAll(keepingCapacity: true)
            lruOrder.removeAll(keepingCapacity: true)
            if lastFontSize != fontSize || cachedFont == nil {
                cachedFont = NSFont.systemFont(ofSize: CGFloat(fontSize), weight: .semibold) as CTFont
            }
            lastFontSize = fontSize
            lastScaleQ = scaleQ
        }

        let key = Key(text: text, colorRGB: colorRGB, fontSize: fontSize, scaleQ: scaleQ)
        if let hit = entries[key] {
            if let idx = lruOrder.firstIndex(of: key) {
                lruOrder.remove(at: idx)
                lruOrder.append(key)
            }
            return hit
        }

        let font = cachedFont ?? (NSFont.systemFont(ofSize: CGFloat(fontSize), weight: .semibold) as CTFont)
        cachedFont = font
        guard let rendered = Self.renderSprite(
            text: text,
            colorRGB: colorRGB,
            font: font,
            colorSpace: Self.srgbColorSpace,
            shadowColor: Self.shadowColor,
            scale: safeScale
        ) else {
            return nil
        }

        entries[key] = rendered
        lruOrder.append(key)
        while lruOrder.count > Self.capacity {
            let evicted = lruOrder.removeFirst()
            entries.removeValue(forKey: evicted)
        }
        return rendered
    }

    private static func renderSprite(
        text: String,
        colorRGB: UInt32,
        font: CTFont,
        colorSpace: CGColorSpace,
        shadowColor: CGColor,
        scale: CGFloat
    ) -> Sprite? {
        let r = CGFloat((colorRGB >> 16) & 0xFF) / 255.0
        let g = CGFloat((colorRGB >> 8) & 0xFF) / 255.0
        let b = CGFloat(colorRGB & 0xFF) / 255.0
        let fgColor = CGColor(colorSpace: colorSpace, components: [r, g, b, 1.0]) ?? CGColor(red: r, green: g, blue: b, alpha: 1.0)

        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(rawValue: kCTFontAttributeName as String): font,
            NSAttributedString.Key(rawValue: kCTForegroundColorAttributeName as String): fgColor,
        ]
        let shadowAttrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(rawValue: kCTFontAttributeName as String): font,
            NSAttributedString.Key(rawValue: kCTForegroundColorAttributeName as String): shadowColor,
        ]

        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
        let shadowLine = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: shadowAttrs))

        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let rawWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        guard rawWidth > 0 else { return nil }

        let pad: CGFloat = 2.0
        let logicalWidth = ceil(rawWidth + pad * 2)
        let logicalHeight = ceil(ascent + descent + pad * 2)
        let pixelWidth = max(1, Int(ceil(logicalWidth * scale)))
        let pixelHeight = max(1, Int(ceil(logicalHeight * scale)))

        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        ctx.scaleBy(x: scale, y: scale)
        ctx.textMatrix = .identity

        let baselineY = pad + descent
        // Drop shadow pass (baked once into sprite instead of per-frame CoreText double draw).
        ctx.textPosition = CGPoint(x: pad + 1.2, y: baselineY - 1.2)
        CTLineDraw(shadowLine, ctx)

        ctx.textPosition = CGPoint(x: pad, y: baselineY)
        CTLineDraw(line, ctx)

        guard let cgImage = ctx.makeImage() else { return nil }
        return Sprite(image: cgImage, logicalSize: CGSize(width: logicalWidth, height: logicalHeight))
    }
}

/// 60/120fps SwiftUI `Canvas` danmaku rendering layer driven by `TimelineView` + pre-rasterized sprites.
///
/// Strictly gates the high-refresh animation loop so zero frames render when disabled,
/// invisible, paused, buffering, or when no comments are currently on screen.
public struct DanmakuOverlayView: View {
    public let controller: DanmakuOverlayController
    public let timeline: PlayerTimelineState
    public let settings: DanmakuSettings
    public let isPaused: Bool
    public let isBuffering: Bool
    public let isWindowVisible: Bool

    @Environment(\.displayScale) private var displayScale

    public init(
        controller: DanmakuOverlayController,
        timeline: PlayerTimelineState,
        settings: DanmakuSettings,
        isPaused: Bool,
        isBuffering: Bool = false,
        isWindowVisible: Bool = true
    ) {
        self.controller = controller
        self.timeline = timeline
        self.settings = settings
        self.isPaused = isPaused
        self.isBuffering = isBuffering
        self.isWindowVisible = isWindowVisible
    }

    public var body: some View {
        let shouldShow = settings.enabled
            && settings.opacity > 0
            && isWindowVisible
            && controller.hasLiveComments

        if shouldShow {
            let animate = !isPaused && !isBuffering
            if animate {
                TimelineView(.animation(paused: false)) { _ in
                    Canvas { context, size in
                        let posMs = controller.interpolatedPositionMs(at: ProcessInfo.processInfo.systemUptime)
                        drawDanmaku(in: &context, size: size, posMs: posMs)
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            } else {
                // Static single frame when paused or buffering — stops 120Hz redraw loop completely.
                Canvas { context, size in
                    drawDanmaku(in: &context, size: size, posMs: controller.lastPositionMs)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }

    private func drawDanmaku(in context: inout GraphicsContext, size: CGSize, posMs: Int) {
        guard size.width > 0, size.height > 0 else { return }
        let liveItems = controller.live
        guard !liveItems.isEmpty else { return }

        let fontSize = min(max(settings.fontSize, 12), 72)
        let lineHeight = CGFloat(fontSize) * 1.32
        let areaFraction = CGFloat(min(max(settings.area, 25), 100)) / 100.0
        let usableHeight = max(lineHeight, size.height * areaFraction)
        let maxLanes = max(1, Int((usableHeight / lineHeight).rounded(.down)))
        let alpha = Double(min(max(settings.opacity, 0), 100)) / 100.0
        guard alpha > 0.01 else { return }

        let scrollLifetimeMs = Double(DanmakuSession.scrollLifetimeMs(settings: settings))
        let fixedLifetimeMs = Double(DanmakuSession.fixedLifetimeMs)
        let scale = max(1.0, displayScale)
        let cache = DanmakuSpriteCache.shared

        context.opacity = alpha

        for item in liveItems {
            let ageMs = Double(posMs - item.enteredAtMs)
            guard ageMs >= 0 else { continue }

            let comment = item.comment
            let colorRGB: UInt32 = comment.isColored ? UInt32(comment.color & 0xFFFFFF) : 0xFFFFFF
            guard let sprite = cache.sprite(for: comment.text, colorRGB: colorRGB, fontSize: fontSize, scale: scale) else {
                continue
            }

            let lane = item.lane % maxLanes
            let textSize = sprite.logicalSize
            let origin: CGPoint
            if comment.isScroll {
                guard ageMs <= scrollLifetimeMs else { continue }
                let progress = CGFloat(ageMs / scrollLifetimeMs)
                let totalTravel = size.width + textSize.width
                let x = comment.isReverse
                    ? (-textSize.width + totalTravel * progress)
                    : (size.width - totalTravel * progress)
                let y = 10 + CGFloat(lane) * lineHeight
                origin = CGPoint(x: x, y: y)
            } else {
                guard ageMs <= fixedLifetimeMs else { continue }
                let x = (size.width - textSize.width) / 2.0
                let y: CGFloat
                if comment.isBottom {
                    y = max(10, usableHeight - CGFloat(lane + 1) * lineHeight)
                } else {
                    y = 10 + CGFloat(lane) * lineHeight
                }
                origin = CGPoint(x: x, y: y)
            }

            context.draw(Image(decorative: sprite.image, scale: scale), at: origin, anchor: .topLeading)
        }
    }
}
