import LexinemaSources
@testable import LexinemaUI
import Testing

@Suite("Media Detail Progress Regression Tests")
struct MediaDetailProgressRegressionTests {
    private let ticksPerSecond = 10_000_000

    private func makeCatalogItem(
        id: String = "1",
        title: String = "Sample",
        type: String = "Movie",
        played: Bool = false,
        positionSeconds: Int? = nil,
        runtimeSeconds: Int? = nil,
        seasonNumber: Int? = nil,
        episodeNumber: Int? = nil
    ) -> CatalogItem {
        CatalogItem(
            id: id,
            title: title,
            streamRef: "ref-\(id)",
            played: played,
            positionTicks: positionSeconds.map { $0 * ticksPerSecond },
            runTimeTicks: runtimeSeconds.map { $0 * ticksPerSecond },
            type: type,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber
        )
    }

    @Test("Remote movie computes minute-level clock, hour-level remaining, percent, and zh/en summary")
    func remoteMovieProgressHourAndMinuteFormats() {
        // Watched 20:16 (1216s) out of 2h 20m (8400s) -> remaining 7184s (1h 59m 44s) -> 14%
        let movie = makeCatalogItem(positionSeconds: 20 * 60 + 16, runtimeSeconds: 140 * 60)

        let zh = MediaDetailProgress.fromRemoteMovie(movie, isZh: true)
        #expect(zh != nil)
        #expect(zh?.watchedText == "20:16")
        #expect(zh?.remainingText == "剩余 1 小时 59 分钟")
        #expect(zh?.percentText == "14%")
        #expect(zh?.episodeBadge == nil)
        #expect(zh?.fraction != nil)
        #expect(abs((zh?.fraction ?? 0) - (1216.0 / 8400.0)) < 0.0001)
        #expect(zh?.summaryText(isZh: true) == "已观看 20:16 · 剩余 1 小时 59 分钟 · 14%")

        let en = MediaDetailProgress.fromRemoteMovie(movie, isZh: false)
        #expect(en?.remainingText == "1h 59m left")
        #expect(en?.summaryText(isZh: false) == "Watched 20:16 · 1h 59m left · 14%")

        // Hour-level watched clock & sub-minute remaining
        let nearEnd = makeCatalogItem(positionSeconds: 3912, runtimeSeconds: 3950) // 1:05:12, 38s left
        let nearEndZh = MediaDetailProgress.fromRemoteMovie(nearEnd, isZh: true)
        #expect(nearEndZh?.watchedText == "1:05:12")
        #expect(nearEndZh?.remainingText == "剩余不足 1 分钟")
        #expect(nearEndZh?.percentText == "99%")

        let nearEndEn = MediaDetailProgress.fromRemoteMovie(nearEnd, isZh: false)
        #expect(nearEndEn?.remainingText == "<1m left")
    }

    @Test("Remote movie returns nil for zero or missing position, retains rewatch when played with position")
    func remoteMovieZeroAndRewatch() {
        #expect(MediaDetailProgress.fromRemoteMovie(makeCatalogItem(positionSeconds: nil, runtimeSeconds: 3600), isZh: true) == nil)
        #expect(MediaDetailProgress.fromRemoteMovie(makeCatalogItem(positionSeconds: 0, runtimeSeconds: 3600), isZh: true) == nil)

        let rewatch = makeCatalogItem(played: true, positionSeconds: 600, runtimeSeconds: 3600)
        let progress = MediaDetailProgress.fromRemoteMovie(rewatch, isZh: true)
        #expect(progress?.watchedText == "10:00")
        #expect(progress?.percentText == "17%")
    }

    @Test("Remote episode includes SxxExx badge and fallback episode number")
    func remoteEpisodeBadgeAndSummary() {
        let ep = makeCatalogItem(
            id: "ep3",
            title: "Episode Three",
            type: "Episode",
            positionSeconds: 12 * 60 + 30,
            runtimeSeconds: 45 * 60, // remaining 32m 30s -> 32m
            seasonNumber: 1,
            episodeNumber: 3
        )
        let zh = MediaDetailProgress.fromRemoteEpisode(ep, isZh: true)
        #expect(zh?.episodeBadge == "S01E03")
        #expect(zh?.watchedText == "12:30")
        #expect(zh?.remainingText == "剩余 32 分钟")
        #expect(zh?.summaryText(isZh: true) == "正在观看 S01E03 · 已看 12:30 · 剩余 32 分钟")

        let en = MediaDetailProgress.fromRemoteEpisode(ep, isZh: false)
        #expect(en?.summaryText(isZh: false) == "Watching S01E03 · Watched 12:30 · 32m left")

        let noSeason = makeCatalogItem(
            id: "ep5",
            type: "Episode",
            positionSeconds: 120,
            runtimeSeconds: 1200,
            seasonNumber: nil,
            episodeNumber: 5
        )
        #expect(MediaDetailProgress.fromRemoteEpisode(noSeason, isZh: true)?.episodeBadge == "第5集")
        #expect(MediaDetailProgress.fromRemoteEpisode(noSeason, isZh: false)?.episodeBadge == "E5")
        #expect(MediaDetailProgress.fromRemoteEpisode(makeCatalogItem(type: "Episode", positionSeconds: 0), isZh: true) == nil)
    }

    @Test("Local movie handles runtime present, runtime missing, and played entries")
    func localMovieProgress() {
        // With runtime
        let withRuntime = MediaDetailProgress.fromLocal(
            positionMs: (15 * 60 + 5) * 1000,
            runtimeMs: 60 * 60 * 1000,
            played: false,
            isZh: true
        )
        #expect(withRuntime?.watchedText == "15:05")
        #expect(withRuntime?.remainingText == "剩余 44 分钟")
        #expect(withRuntime?.percentText == "25%")
        #expect(withRuntime?.summaryText(isZh: true) == "已观看 15:05 · 剩余 44 分钟 · 25%")

        // Without runtime -> degrades to watched text only
        let noRuntime = MediaDetailProgress.fromLocal(
            positionMs: (20 * 60 + 16) * 1000,
            runtimeMs: nil,
            played: false,
            isZh: true
        )
        #expect(noRuntime?.fraction == nil)
        #expect(noRuntime?.remainingText == nil)
        #expect(noRuntime?.percentText == nil)
        #expect(noRuntime?.summaryText(isZh: true) == "已观看 20:16")

        let zeroRuntime = MediaDetailProgress.fromLocal(
            positionMs: 30_000,
            runtimeMs: 0,
            played: false,
            isZh: false
        )
        #expect(zeroRuntime?.fraction == nil)
        #expect(zeroRuntime?.summaryText(isZh: false) == "Watched 00:30")

        // Played or zero position -> nil
        #expect(MediaDetailProgress.fromLocal(positionMs: 600_000, runtimeMs: 3_600_000, played: true, isZh: true) == nil)
        #expect(MediaDetailProgress.fromLocal(positionMs: 0, runtimeMs: 3_600_000, played: false, isZh: true) == nil)
        #expect(MediaDetailProgress.fromLocal(positionMs: nil, runtimeMs: 3_600_000, played: false, isZh: true) == nil)
    }

    @Test("Local episode card progress covers boundaries")
    func localCardProgressBoundaries() {
        #expect(MediaDetailProgress.localCardProgress(positionMs: 0, runtimeMs: 1000, played: false) == nil)
        #expect(MediaDetailProgress.localCardProgress(positionMs: nil, runtimeMs: 1000, played: false) == nil)
        #expect(MediaDetailProgress.localCardProgress(positionMs: 500, runtimeMs: nil, played: false) == nil)
        #expect(MediaDetailProgress.localCardProgress(positionMs: 500, runtimeMs: 0, played: false) == nil)
        #expect(MediaDetailProgress.localCardProgress(positionMs: 500, runtimeMs: 1000, played: true) == nil)

        let mid = MediaDetailProgress.localCardProgress(positionMs: 250, runtimeMs: 1000, played: false)
        #expect(mid != nil)
        #expect(abs((mid ?? 0) - 0.25) < 0.0001)

        // Over total runtime clamps to 1.0
        #expect(MediaDetailProgress.localCardProgress(positionMs: 1500, runtimeMs: 1000, played: false) == 1.0)
    }
}
