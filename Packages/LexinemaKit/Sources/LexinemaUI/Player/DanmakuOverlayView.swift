import LexinemaDanmaku
import Observation
import SwiftUI

/// Pure live-window danmaku state machine decoupled from SwiftUI views
/// so windowing, seek rebuilds, expiry, and lane allocation are 100% unit-testable.
@MainActor
public final class DanmakuOverlayController {
    public static let seekResetMs = 2500
    public static let maxLiveCount = 80

    public private(set) var session: DanmakuSession
    public private(set) var live: [LiveDanmaku] = []
    public private(set) var lastPositionMs: Int = 0

    public init(session: DanmakuSession = DanmakuSession(settings: DanmakuSettings(), comments: [])) {
        self.session = session
    }

    public var settings: DanmakuSettings { session.settings }

    /// Replaces the backing session (e.g. after matching, importing XML, or changing filter settings)
    /// and immediately populates comments currently active around `currentPositionMs`.
    public func replaceSession(_ next: DanmakuSession, currentPositionMs: Int) {
        session = next
        rebuildWindow(at: currentPositionMs)
    }

    public func reset() {
        live.removeAll()
        lastPositionMs = 0
    }

    /// Advances the active danmaku set to `positionMs`.
    /// - Small forward deltas (`<= 2.5s`) incrementally enter comments in `[prev, positionMs)`.
    /// - Large forward jumps or backward seeks rebuild the active window around `positionMs`
    ///   so comments already in-flight appear naturally without stale overlap.
    public func advance(to positionMs: Int) {
        let clampedPos = max(0, positionMs)
        let prev = lastPositionMs
        let lifetimeMs = DanmakuSession.scrollLifetimeMs(settings: session.settings)

        if clampedPos < prev - Self.seekResetMs || clampedPos > prev + Self.seekResetMs {
            rebuildWindow(at: clampedPos)
            return
        }

        // Ignore tiny backwards jitter inside the threshold without dropping active comments.
        if clampedPos > prev {
            for comment in session.commentsIn(fromMs: prev, toMs: clampedPos) {
                append(comment, nowMs: comment.timeMs, lifetimeMs: lifetimeMs)
            }
        }

        lastPositionMs = clampedPos
        pruneExpired(at: clampedPos, lifetimeMs: lifetimeMs)
    }

    /// Rebuilds the visible set cleanly after a seek or session reload.
    public func rebuildWindow(at positionMs: Int) {
        let clampedPos = max(0, positionMs)
        live.removeAll(keepingCapacity: true)
        lastPositionMs = clampedPos

        let lifetimeMs = DanmakuSession.scrollLifetimeMs(settings: session.settings)
        let windowStart = max(0, clampedPos - lifetimeMs)
        for comment in session.commentsIn(fromMs: windowStart, toMs: clampedPos + 1) {
            let age = clampedPos - comment.timeMs
            let maxAge = comment.isScroll ? lifetimeMs : DanmakuSession.fixedLifetimeMs
            guard age >= 0 && age <= maxAge else { continue }
            append(comment, nowMs: clampedPos, lifetimeMs: lifetimeMs)
        }
        pruneExpired(at: clampedPos, lifetimeMs: lifetimeMs)
    }

    private func append(_ comment: DanmakuComment, nowMs: Int, lifetimeMs: Int) {
        let lane: Int
        if comment.isScroll {
            lane = DanmakuSession.pickScrollLane(live: live, nowMs: nowMs, lifetimeMs: lifetimeMs)
        } else {
            lane = DanmakuSession.pickFixedLane(live: live, nowMs: nowMs, bottom: comment.isBottom)
        }
        live.append(LiveDanmaku(comment: comment, lane: lane, enteredAtMs: comment.timeMs))
        if live.count > Self.maxLiveCount {
            live.removeFirst(live.count - Self.maxLiveCount)
        }
    }

    private func pruneExpired(at posMs: Int, lifetimeMs: Int) {
        live.removeAll { item in
            let age = posMs - item.enteredAtMs
            if age < 0 { return true }
            return item.comment.isScroll
                ? age > lifetimeMs
                : age > DanmakuSession.fixedLifetimeMs
        }
    }
}

/// 60/120fps SwiftUI `Canvas` danmaku rendering layer driven by `TimelineView`.
///
/// Always `.allowsHitTesting(false)` so pointer clicks, drags, and subtitle
/// word-hover events pass straight through to the layers underneath.
public struct DanmakuOverlayView: View {
    public let controller: DanmakuOverlayController
    public let timeline: PlayerTimelineState
    public let settings: DanmakuSettings
    public let isPaused: Bool

    public init(
        controller: DanmakuOverlayController,
        timeline: PlayerTimelineState,
        settings: DanmakuSettings,
        isPaused: Bool
    ) {
        self.controller = controller
        self.timeline = timeline
        self.settings = settings
        self.isPaused = isPaused
    }

    public var body: some View {
        if settings.enabled && !controller.session.comments.isEmpty {
            TimelineView(.animation(paused: isPaused)) { _ in
                Canvas { context, size in
                    drawDanmaku(in: &context, size: size)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func drawDanmaku(in context: inout GraphicsContext, size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let posMs = timeline.positionMs
        let liveItems = controller.live
        guard !liveItems.isEmpty else { return }

        let fontSize = CGFloat(min(max(settings.fontSize, 12), 72))
        let lineHeight = fontSize * 1.32
        let areaFraction = CGFloat(min(max(settings.area, 25), 100)) / 100.0
        let usableHeight = max(lineHeight, size.height * areaFraction)
        let maxLanes = max(1, Int((usableHeight / lineHeight).rounded(.down)))
        let alpha = Double(min(max(settings.opacity, 0), 100)) / 100.0
        guard alpha > 0.01 else { return }

        let scrollLifetimeMs = Double(DanmakuSession.scrollLifetimeMs(settings: settings))
        let fixedLifetimeMs = Double(DanmakuSession.fixedLifetimeMs)
        let font = Font.system(size: fontSize, weight: .semibold)

        context.opacity = alpha

        for item in liveItems {
            let ageMs = Double(posMs - item.enteredAtMs)
            guard ageMs >= 0 else { continue }

            let comment = item.comment
            let textColor: Color = comment.isColored
                ? Color(rgb: UInt32(comment.color & 0xFFFFFF))
                : .white

            let lane = item.lane % maxLanes
            let text = Text(comment.text).font(font).foregroundColor(textColor)
            let resolved = context.resolve(text)
            let textSize = resolved.measure(in: CGSize(width: 4096, height: lineHeight * 1.5))

            let shadowText = Text(comment.text).font(font).foregroundColor(.black.opacity(0.75))
            let resolvedShadow = context.resolve(shadowText)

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

            // Crisp dark drop offset for contrast over bright video frames.
            context.draw(resolvedShadow, at: CGPoint(x: origin.x + 1.2, y: origin.y + 1.2), anchor: .topLeading)
            context.draw(resolved, at: origin, anchor: .topLeading)
        }
    }
}
