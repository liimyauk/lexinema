import Foundation
import LexinemaCore
import LexinemaSources
import LexinemaState
import Testing

@Suite("HomeAggregator Tests")
struct HomeAggregatorTests {
    private func scoped(
        sourceId: String = "s1",
        sourceName: String = "Emby",
        kind: SourceKind = .emby,
        id: String,
        title: String,
        type: String = "Movie",
        posterUrl: String? = nil,
        stillUrl: String? = nil,
        backdropUrl: String? = nil,
        rating: Double? = nil,
        lastPlayedDate: String? = nil,
        positionTicks: Int? = nil,
        runTimeTicks: Int? = nil,
        seriesId: String? = nil,
        seriesName: String? = nil,
        seasonNumber: Int? = nil,
        episodeNumber: Int? = nil
    ) -> ScopedCatalogItem {
        ScopedCatalogItem(
            sourceId: sourceId,
            sourceName: sourceName,
            sourceKind: kind,
            item: CatalogItem(
                id: id,
                title: title,
                streamRef: "ref-\(id)",
                posterUrl: posterUrl,
                stillUrl: stillUrl,
                backdropUrl: backdropUrl,
                communityRating: rating,
                positionTicks: positionTicks,
                runTimeTicks: runTimeTicks,
                lastPlayedDate: lastPlayedDate,
                type: type,
                seriesId: seriesId,
                seriesName: seriesName,
                seasonNumber: seasonNumber,
                episodeNumber: episodeNumber
            )
        )
    }

    @Test("catalogProgressOf and catalogRemainingTextOf format valid ticks and reject finished items")
    func progressAndRemainingFormatting() {
        let hour = 3600 * 10_000_000
        let item = CatalogItem(
            id: "1",
            title: "Film",
            streamRef: "r",
            positionTicks: hour / 2,
            runTimeTicks: hour
        )
        #expect(catalogProgressOf(item) == 0.5)
        #expect(catalogRemainingTextOf(item, isZh: true) == "剩余 30 分钟")
        #expect(catalogRemainingTextOf(item, isZh: false) == "30m left")

        let finished = CatalogItem(id: "2", title: "Done", streamRef: "r", positionTicks: hour, runTimeTicks: hour)
        #expect(catalogRemainingTextOf(finished, isZh: true) == nil)

        let zero = CatalogItem(id: "3", title: "Unstarted", streamRef: "r", positionTicks: 0, runTimeTicks: hour)
        #expect(catalogProgressOf(zero) == nil)
    }

    @Test("cleanCatalogEpisodeName strips redundant series and SxxExx prefixes")
    func cleanEpisodeNameStripsPrefixes() {
        let ep1 = CatalogItem(
            id: "1",
            title: "Severance · S01E02 Half Loop",
            streamRef: "r",
            type: "Episode",
            seriesName: "Severance",
            seasonNumber: 1,
            episodeNumber: 2
        )
        #expect(cleanCatalogEpisodeName(ep1, isZh: false) == "Half Loop")

        let ep2 = CatalogItem(
            id: "2",
            title: "Severance · S01E03",
            streamRef: "r",
            type: "Episode",
            seriesName: "Severance",
            seasonNumber: 1,
            episodeNumber: 3
        )
        #expect(cleanCatalogEpisodeName(ep2, isZh: true) == "第 3 集")
        #expect(cleanCatalogEpisodeName(ep2, isZh: false) == "Episode 3")
    }

    @Test("mergeUpNextItems sorts resume descending, deduplicates local overlap and nextUp same series")
    func mergeUpNextItemsOrderingAndDedup() {
        let rOld = scoped(
            id: "ep1",
            title: "Show A · S01E01 Pilot",
            type: "Episode",
            lastPlayedDate: "2026-10-01T10:00:00Z",
            seriesId: "show-a",
            seriesName: "Show A",
            seasonNumber: 1,
            episodeNumber: 1
        )
        let rNew = scoped(
            id: "m1",
            title: "Movie B",
            lastPlayedDate: "2026-10-05T12:00:00Z"
        )
        let rNoDate = scoped(id: "m2", title: "Movie C")

        let localDup = QueueItem(
            key: "loc-dup",
            title: "Dup Movie B",
            target: StreamTarget(url: "http://x"),
            sourceId: "s1",
            remoteItemId: "m1"
        )
        let localUnique = QueueItem(
            key: "loc-1",
            title: "Local Film",
            target: StreamTarget(localPath: "/film.mp4")
        )

        let nextUpSameSeries = scoped(
            id: "ep2",
            title: "Show A · S01E02 Second",
            type: "Episode",
            seriesId: "show-a",
            seriesName: "Show A",
            seasonNumber: 1,
            episodeNumber: 2
        )
        let nextUpFresh = scoped(
            id: "ep3",
            title: "Show D · S02E01 Return",
            type: "Episode",
            seriesId: "show-d",
            seriesName: "Show D",
            seasonNumber: 2,
            episodeNumber: 1
        )

        let merged = mergeUpNextItems(
            remoteResume: [rOld, rNoDate, rNew],
            remoteNextUp: [nextUpSameSeries, nextUpFresh],
            localWatching: [localDup, localUnique],
            showSourceBadge: true,
            isZh: false
        )

        #expect(merged.map(\.id) == ["r:s1:m1", "r:s1:ep1", "r:s1:m2", "l:loc-1", "r:s1:ep3"])
        #expect(merged.first?.sourceBadge == "Emby")
        #expect(merged[3].sourceBadge == "Local")
        #expect(merged[4].isNextUp == true)
        #expect(merged[4].badge == "S02E01")
    }

    @Test("buildNextUpOnly and buildResumeOnly split correctly without series duplicates")
    func splitNextUpAndResume() {
        let r = scoped(id: "e1", title: "Ep1", type: "Episode", seriesId: "ser1", seriesName: "S1")
        let n1 = scoped(id: "e2", title: "Ep2", type: "Episode", seriesId: "ser1", seriesName: "S1")
        let n2 = scoped(id: "e3", title: "Ep3", type: "Episode", seriesId: "ser2", seriesName: "S2")
        let loc = QueueItem(key: "l1", title: "Local", target: StreamTarget(localPath: "/l.mp4"))

        let nextOnly = buildNextUpOnly(remoteResume: [r], remoteNextUp: [n1, n2])
        #expect(nextOnly.map(\.id) == ["r:s1:e3"])

        let resumeOnly = buildResumeOnly(remoteResume: [r], localWatching: [loc])
        #expect(resumeOnly.map(\.id) == ["r:s1:e1", "l:l1"])
    }

    @Test("buildHeroPool respects off, featured alternation, upNext, random, and wide-art preference")
    func buildHeroPoolModes() {
        let mPosterOnly = scoped(id: "m1", title: "M1", type: "Movie", posterUrl: "p1")
        let mWide = scoped(id: "m2", title: "M2", type: "Movie", backdropUrl: "b2")
        let sWide = scoped(id: "s1", title: "S1", type: "Series", backdropUrl: "sb1")
        let rWide = scoped(id: "r1", title: "R1", type: "Movie", stillUrl: "st1")
        let randPick = scoped(id: "x1", title: "Rand", type: "Movie", backdropUrl: "bx1")
        let localItem = QueueItem(key: "loc", title: "Loc", target: StreamTarget(localPath: "/x.mp4"))

        #expect(buildHeroPool(
            mode: .off,
            latest: [mWide],
            resume: [rWide],
            nextUp: [],
            randomPicks: [randPick],
            localResume: [localItem],
            localRecent: []
        ).isEmpty)

        let featured = buildHeroPool(
            mode: .featured,
            latest: [mPosterOnly, mWide, sWide],
            resume: [],
            nextUp: [],
            randomPicks: [],
            localResume: [localItem],
            localRecent: [],
            limit: 4
        )
        #expect(featured.map(\.uniqueKey) == ["r:s1:m2", "r:s1:s1", "r:s1:m1", "l:loc"])

        let upNext = buildHeroPool(
            mode: .upNext,
            latest: [mWide],
            resume: [rWide],
            nextUp: [],
            randomPicks: [],
            localResume: [localItem],
            localRecent: [],
            limit: 3
        )
        #expect(upNext.map(\.uniqueKey) == ["r:s1:r1", "l:loc", "r:s1:m2"])

        let random = buildHeroPool(
            mode: .random,
            latest: [mWide],
            resume: [],
            nextUp: [],
            randomPicks: [randPick],
            localResume: [],
            localRecent: [],
            limit: 2
        )
        #expect(random.map(\.uniqueKey) == ["r:s1:x1", "r:s1:m2"])
    }

    @Test("collectSimilarSeeds orders recentlyPlayed > resume(episode collapsed to series) > favorites")
    func collectSimilarSeedsPriority() {
        let playedOld = scoped(id: "p1", title: "Old", type: "Movie", lastPlayedDate: "2026-09-01T00:00:00Z")
        let playedNew = scoped(id: "p2", title: "New", type: "Series", lastPlayedDate: "2026-10-01T00:00:00Z")
        let resumeEp = scoped(id: "ep9", title: "Ep 9", type: "Episode", seriesId: "ser9", seriesName: "Series 9")
        let favDup = scoped(id: "ser9", title: "Series 9", type: "Series")
        let favUnique = scoped(id: "f1", title: "Fav Movie", type: "Movie")

        let seeds = collectSimilarSeeds(
            recentlyPlayed: [playedOld, playedNew],
            resume: [resumeEp],
            favorites: [favDup, favUnique],
            maxSeeds: 8
        )
        #expect(seeds.map(\.itemId) == ["p2", "p1", "ser9", "f1"])
        #expect(seeds[2].title == "Series 9")
    }

    @Test("sortTopRatedItems sorts descending stably and pushes missing ratings to tail")
    func sortTopRatedStability() {
        let a = scoped(id: "a", title: "A", rating: 7.5)
        let b = scoped(id: "b", title: "B", rating: nil)
        let c = scoped(id: "c", title: "C", rating: 9.1)
        let d = scoped(id: "d", title: "D", rating: 7.5)
        let e = scoped(id: "e", title: "E", rating: 0)

        let sorted = sortTopRatedItems([a, b, c, d, e])
        #expect(sorted.map(\.item.id) == ["c", "a", "d", "b", "e"])
    }

    @Test("ServerLibraryPrefs reorders views and hides excluded IDs")
    func serverLibraryPrefsOrderingAndVisibility() {
        let views = [
            CatalogView(id: "movies", name: "Movies"),
            CatalogView(id: "shows", name: "Shows"),
            CatalogView(id: "music", name: "Music"),
            CatalogView(id: "anime", name: "Anime"),
        ]
        let prefs = ServerLibraryPrefs(order: ["shows", "movies"], hidden: ["music"])
        let result = prefs.apply(to: views)
        #expect(result.map(\.id) == ["shows", "movies", "anime"])
    }
}
