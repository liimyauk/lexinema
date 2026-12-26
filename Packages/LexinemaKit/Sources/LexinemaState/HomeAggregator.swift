import Foundation
import LexinemaCore
import LexinemaSources

// MARK: - Home Aggregation Models (port of lib/ui/home_aggregator.dart)

/// Remote catalog item paired with its owning server source metadata.
public struct ScopedCatalogItem: Sendable, Equatable, Hashable, Identifiable {
    public let sourceId: String
    public let sourceName: String
    public let sourceKind: SourceKind
    public let item: CatalogItem

    public init(
        sourceId: String,
        sourceName: String,
        sourceKind: SourceKind,
        item: CatalogItem
    ) {
        self.sourceId = sourceId
        self.sourceName = sourceName
        self.sourceKind = sourceKind
        self.item = item
    }

    public var uniqueKey: String { "\(sourceId):\(item.id)" }
    public var id: String { uniqueKey }
}

/// Media server library view paired with its owning server source metadata.
public struct HomeLibraryEntry: Sendable, Equatable, Hashable, Identifiable {
    public let sourceId: String
    public let sourceName: String
    public let sourceKind: SourceKind
    public let view: CatalogView
    public let posterUrl: String?
    public let headers: [String: String]

    public init(
        sourceId: String,
        sourceName: String,
        sourceKind: SourceKind,
        view: CatalogView,
        posterUrl: String? = nil,
        headers: [String: String] = [:]
    ) {
        self.sourceId = sourceId
        self.sourceName = sourceName
        self.sourceKind = sourceKind
        self.view = view
        self.posterUrl = posterUrl
        self.headers = headers
    }

    public var uniqueKey: String { "\(sourceId):\(view.id)" }
    public var id: String { uniqueKey }
}

/// Unified render entry for "Up Next / Continue Watching / Next Up".
public struct UpNextEntry: Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let badge: String?
    public let remainingText: String?
    public let imageUrl: String?
    public let fallbackImageUrl: String?
    public let progress: Double?
    public let isNextUp: Bool
    public let sourceBadge: String?
    public let remote: ScopedCatalogItem?
    public let local: QueueItem?

    public init(
        id: String,
        title: String,
        isNextUp: Bool,
        subtitle: String? = nil,
        badge: String? = nil,
        remainingText: String? = nil,
        imageUrl: String? = nil,
        fallbackImageUrl: String? = nil,
        progress: Double? = nil,
        sourceBadge: String? = nil,
        remote: ScopedCatalogItem? = nil,
        local: QueueItem? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.badge = badge
        self.remainingText = remainingText
        self.imageUrl = imageUrl
        self.fallbackImageUrl = fallbackImageUrl
        self.progress = progress
        self.isNextUp = isNextUp
        self.sourceBadge = sourceBadge
        self.remote = remote
        self.local = local
    }
}

/// Hero carousel candidate (either a remote catalog item or a local queue item).
public enum HeroCandidate: Sendable, Equatable, Identifiable {
    case remote(ScopedCatalogItem)
    case local(QueueItem)

    public var remoteItem: ScopedCatalogItem? {
        if case let .remote(value) = self { return value }
        return nil
    }

    public var localItem: QueueItem? {
        if case let .local(value) = self { return value }
        return nil
    }

    public var uniqueKey: String {
        switch self {
        case let .remote(item): return "r:\(item.uniqueKey)"
        case let .local(item): return "l:\(item.key)"
        }
    }

    public var id: String { uniqueKey }
}

/// Per-server library visibility and ordering preferences (`server-home-libraries-<id>`).
public struct ServerLibraryPrefs: Sendable, Equatable {
    public var order: [String]
    public var hidden: Set<String>
    public var showLatestByLibrary: Bool

    public init(
        order: [String] = [],
        hidden: Set<String> = [],
        showLatestByLibrary: Bool = true
    ) {
        self.order = order
        self.hidden = hidden
        self.showLatestByLibrary = showLatestByLibrary
    }

    public func apply(to views: [CatalogView]) -> [CatalogView] {
        guard !views.isEmpty else { return [] }
        var ordered = views
        if !order.isEmpty {
            let indexById = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($0.element, $0.offset) })
            ordered.sort { a, b in
                switch (indexById[a.id], indexById[b.id]) {
                case (nil, nil): return false
                case (nil, _): return false
                case (_, nil): return true
                case let (ia?, ib?): return ia < ib
                }
            }
        }
        return ordered.filter { !hidden.contains($0.id) }
    }
}

/// Recommendation seed for "Because You Watched" (Movie or Series).
public struct SimilarSeed: Sendable, Equatable, Hashable, Identifiable {
    public let sourceId: String
    public let sourceName: String
    public let sourceKind: SourceKind
    public let itemId: String
    public let title: String
    public let lastPlayedDate: String?

    public init(
        sourceId: String,
        sourceName: String,
        sourceKind: SourceKind,
        itemId: String,
        title: String,
        lastPlayedDate: String? = nil
    ) {
        self.sourceId = sourceId
        self.sourceName = sourceName
        self.sourceKind = sourceKind
        self.itemId = itemId
        self.title = title
        self.lastPlayedDate = lastPlayedDate
    }

    public var uniqueKey: String { "\(sourceId):\(itemId)" }
    public var id: String { uniqueKey }
}

// MARK: - Formatting helpers

/// Resume progress in `0.0...1.0`; `nil` when absent or zero.
public func catalogProgressOf(_ item: CatalogItem) -> Double? {
    guard let total = item.runTimeTicks, total > 0,
          let pos = item.positionTicks, pos > 0 else {
        return nil
    }
    return min(max(Double(pos) / Double(total), 0.0), 1.0)
}

/// Remaining duration label (`剩余 42 分钟` / `42m left`), or `nil` if complete/unknown.
public func catalogRemainingTextOf(_ item: CatalogItem, isZh: Bool = true) -> String? {
    guard let total = item.runTimeTicks, total > 0,
          let pos = item.positionTicks, pos > 0,
          pos < total else {
        return nil
    }
    let remainMin = Int(ceil(Double(total - pos) / 10_000_000.0 / 60.0))
    guard remainMin > 0 else { return nil }
    return isZh ? "剩余 \(remainMin) 分钟" : "\(remainMin)m left"
}

/// Episode code badge such as `S01E03`.
public func formatEpisodeCode(season: Int?, episode: Int?) -> String? {
    guard let season, let episode else { return nil }
    return String(format: "S%02dE%02d", season, episode)
}

/// Strips redundant `<SeriesName> · SxxExx` prefixes from an episode title.
public func cleanCatalogEpisodeName(_ item: CatalogItem, isZh: Bool = true) -> String {
    var text = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
    if let code = formatEpisodeCode(season: item.seasonNumber, episode: item.episodeNumber) {
        let marker = " · \(code)"
        if let range = text.range(of: marker) {
            text = String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if text.hasPrefix(code) {
            text = String(text.dropFirst(code.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
    if let seriesName = item.seriesName, !seriesName.isEmpty {
        let prefix = "\(seriesName) · "
        if text.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
    if text.isEmpty, let ep = item.episodeNumber {
        return isZh ? "第 \(ep) 集" : "Episode \(ep)"
    }
    return text
}

// MARK: - Aggregation functions

/// Merge and deduplicate multi-source resume items, local watching items, and next-up items.
///
/// Order:
/// 1. Remote resume items sorted by `lastPlayedDate` descending (missing dates preserve order at tail);
/// 2. Local watching items excluding any matching `sourceId:remoteItemId` already in remote resume;
/// 3. Remote next-up items excluding matching `sourceId:itemId` and matching `sourceId:seriesId`.
public func mergeUpNextItems(
    remoteResume: [ScopedCatalogItem],
    remoteNextUp: [ScopedCatalogItem],
    localWatching: [QueueItem],
    showSourceBadge: Bool = false,
    isZh: Bool = true
) -> [UpNextEntry] {
    var out: [UpNextEntry] = []
    var seenRemoteIds = Set<String>()
    var seenSeriesKeys = Set<String>()

    let sortedResume = sortByLastPlayedDesc(remoteResume, dateOf: { $0.item.lastPlayedDate })

    for scoped in sortedResume {
        guard seenRemoteIds.insert(scoped.uniqueKey).inserted else { continue }
        if let sid = scoped.item.seriesId, !sid.isEmpty {
            seenSeriesKeys.insert("\(scoped.sourceId):\(sid)")
        }
        out.append(remoteToUpNext(scoped, isNextUp: false, showSourceBadge: showSourceBadge, isZh: isZh))
    }

    for local in localWatching {
        if let sourceId = local.sourceId, let remoteItemId = local.remoteItemId {
            if seenRemoteIds.contains("\(sourceId):\(remoteItemId)") {
                continue
            }
        }
        out.append(localToUpNext(local, showSourceBadge: showSourceBadge, isZh: isZh))
    }

    for scoped in remoteNextUp {
        if seenRemoteIds.contains(scoped.uniqueKey) { continue }
        if let sid = scoped.item.seriesId, !sid.isEmpty,
           seenSeriesKeys.contains("\(scoped.sourceId):\(sid)") {
            continue
        }
        seenRemoteIds.insert(scoped.uniqueKey)
        if let sid = scoped.item.seriesId, !sid.isEmpty {
            seenSeriesKeys.insert("\(scoped.sourceId):\(sid)")
        }
        out.append(remoteToUpNext(scoped, isNextUp: true, showSourceBadge: showSourceBadge, isZh: isZh))
    }

    return out
}

/// Split-mode "Next Up" list deduplicated against `remoteResume` and by series.
public func buildNextUpOnly(
    remoteResume: [ScopedCatalogItem],
    remoteNextUp: [ScopedCatalogItem],
    showSourceBadge: Bool = false,
    isZh: Bool = true
) -> [UpNextEntry] {
    var seenIds = Set(remoteResume.map(\.uniqueKey))
    var seenSeries = Set(remoteResume.compactMap { scoped -> String? in
        guard let sid = scoped.item.seriesId, !sid.isEmpty else { return nil }
        return "\(scoped.sourceId):\(sid)"
    })
    var out: [UpNextEntry] = []
    for scoped in remoteNextUp {
        guard seenIds.insert(scoped.uniqueKey).inserted else { continue }
        if let sid = scoped.item.seriesId, !sid.isEmpty {
            guard seenSeries.insert("\(scoped.sourceId):\(sid)").inserted else { continue }
        }
        out.append(remoteToUpNext(scoped, isNextUp: true, showSourceBadge: showSourceBadge, isZh: isZh))
    }
    return out
}

/// Continue-watching list only (remote + local deduplicated).
public func buildResumeOnly(
    remoteResume: [ScopedCatalogItem],
    localWatching: [QueueItem],
    showSourceBadge: Bool = false,
    isZh: Bool = true
) -> [UpNextEntry] {
    mergeUpNextItems(
        remoteResume: remoteResume,
        remoteNextUp: [],
        localWatching: localWatching,
        showSourceBadge: showSourceBadge,
        isZh: isZh
    )
}

/// Build the Hero carousel candidate pool according to `mode`, preferring wide art (`backdropUrl` / `stillUrl`).
public func buildHeroPool(
    mode: HomeHeroSource,
    latest: [ScopedCatalogItem],
    resume: [ScopedCatalogItem],
    nextUp: [ScopedCatalogItem],
    randomPicks: [ScopedCatalogItem],
    localResume: [QueueItem],
    localRecent: [QueueItem],
    limit: Int = 8
) -> [HeroCandidate] {
    guard mode != .off, limit > 0 else { return [] }

    var seen = Set<String>()
    var out: [HeroCandidate] = []

    func addRemote(_ item: ScopedCatalogItem) {
        guard out.count < limit else { return }
        let key = "r:\(item.uniqueKey)"
        if seen.insert(key).inserted {
            out.append(.remote(item))
        }
    }

    func addLocal(_ item: QueueItem) {
        guard out.count < limit else { return }
        if let sid = item.sourceId, let rid = item.remoteItemId,
           seen.contains("r:\(sid):\(rid)") {
            return
        }
        let key = "l:\(item.key)"
        if seen.insert(key).inserted {
            out.append(.local(item))
        }
    }

    switch mode {
    case .off:
        return []
    case .upNext:
        for s in preferWideArt(resume + nextUp) { addRemote(s) }
        for it in localResume { addLocal(it) }
        for s in preferWideArt(latest) { addRemote(s) }
        for it in localRecent { addLocal(it) }
        return out
    case .random:
        for s in preferWideArt(randomPicks) { addRemote(s) }
        for s in preferWideArt(latest) { addRemote(s) }
        for it in localRecent + localResume { addLocal(it) }
        return out
    case .featured:
        var movies: [ScopedCatalogItem] = []
        var shows: [ScopedCatalogItem] = []
        var others: [ScopedCatalogItem] = []
        var bucketSeen = Set<String>()
        for s in latest + resume + nextUp {
            guard bucketSeen.insert(s.uniqueKey).inserted else { continue }
            if s.item.type == "Movie" {
                movies.append(s)
            } else if s.item.isSeries || s.item.isEpisode {
                shows.append(s)
            } else {
                others.append(s)
            }
        }
        let orderedMovies = preferWideArt(movies)
        let orderedShows = preferWideArt(shows)
        let orderedOthers = preferWideArt(others)

        var mi = 0
        var si = 0
        while out.count < limit && (mi < orderedMovies.count || si < orderedShows.count) {
            if mi < orderedMovies.count {
                addRemote(orderedMovies[mi])
                mi += 1
            }
            if out.count < limit && si < orderedShows.count {
                addRemote(orderedShows[si])
                si += 1
            }
        }
        for s in orderedOthers { addRemote(s) }
        for it in localResume + localRecent { addLocal(it) }
        return out
    }
}

/// Collect "Because You Watched" recommendation seeds in priority order:
/// 1. `recentlyPlayed` (Movie/Series, sorted by `lastPlayedDate` desc);
/// 2. `resume` (Movie/Series directly; Episode collapses to its parent series);
/// 3. `favorites` (Movie/Series).
public func collectSimilarSeeds(
    recentlyPlayed: [ScopedCatalogItem],
    resume: [ScopedCatalogItem],
    favorites: [ScopedCatalogItem],
    maxSeeds: Int = 8
) -> [SimilarSeed] {
    guard maxSeeds > 0 else { return [] }
    var out: [SimilarSeed] = []
    var seen = Set<String>()

    func addSeed(_ seed: SimilarSeed) {
        guard out.count < maxSeeds, !seed.itemId.isEmpty else { return }
        if seen.insert(seed.uniqueKey).inserted {
            out.append(seed)
        }
    }

    let playedSeeds = recentlyPlayed.compactMap { s -> SimilarSeed? in
        guard s.item.type == "Movie" || s.item.isSeries else { return nil }
        return SimilarSeed(
            sourceId: s.sourceId,
            sourceName: s.sourceName,
            sourceKind: s.sourceKind,
            itemId: s.item.id,
            title: s.item.title,
            lastPlayedDate: s.item.lastPlayedDate
        )
    }
    for seed in sortByLastPlayedDesc(playedSeeds, dateOf: { $0.lastPlayedDate }) {
        addSeed(seed)
    }

    for s in resume {
        let it = s.item
        if it.type == "Movie" || it.isSeries {
            addSeed(SimilarSeed(
                sourceId: s.sourceId,
                sourceName: s.sourceName,
                sourceKind: s.sourceKind,
                itemId: it.id,
                title: it.title,
                lastPlayedDate: it.lastPlayedDate
            ))
        } else if it.isEpisode, let sid = it.seriesId, !sid.isEmpty {
            let title = (it.seriesName?.isEmpty == false) ? it.seriesName! : it.title
            addSeed(SimilarSeed(
                sourceId: s.sourceId,
                sourceName: s.sourceName,
                sourceKind: s.sourceKind,
                itemId: sid,
                title: title,
                lastPlayedDate: it.lastPlayedDate
            ))
        }
    }

    for s in favorites {
        guard s.item.type == "Movie" || s.item.isSeries else { continue }
        addSeed(SimilarSeed(
            sourceId: s.sourceId,
            sourceName: s.sourceName,
            sourceKind: s.sourceKind,
            itemId: s.item.id,
            title: s.item.title,
            lastPlayedDate: s.item.lastPlayedDate
        ))
    }

    return out
}

/// Stable descending sort by `communityRating` (missing/zero ratings sink to the tail).
public func sortTopRatedItems(_ items: [ScopedCatalogItem]) -> [ScopedCatalogItem] {
    items.enumerated().sorted { a, b in
        let ra = a.element.item.communityRating ?? 0
        let rb = b.element.item.communityRating ?? 0
        let hasA = ra > 0
        let hasB = rb > 0
        if hasA && hasB {
            if ra != rb { return ra > rb }
            return a.offset < b.offset
        }
        if hasA { return true }
        if hasB { return false }
        return a.offset < b.offset
    }.map(\.element)
}

// MARK: - Private helpers

private func hasWideArt(_ item: CatalogItem) -> Bool {
    (item.backdropUrl?.isEmpty == false) || (item.stillUrl?.isEmpty == false)
}

private func preferWideArt(_ items: [ScopedCatalogItem]) -> [ScopedCatalogItem] {
    var wide: [ScopedCatalogItem] = []
    var rest: [ScopedCatalogItem] = []
    for s in items {
        if hasWideArt(s.item) {
            wide.append(s)
        } else {
            rest.append(s)
        }
    }
    return wide + rest
}

/// Zero-allocation RFC 3339 / ISO 8601 timestamp parser for sorting hot paths.
private func parseISODate(_ raw: String?) -> Date? {
    guard let raw, !raw.isEmpty else { return nil }
    let bytes = Array(raw.utf8)
    let count = bytes.count
    // Minimum: "YYYY-MM-DDTHH:MM:SS" (19 bytes)
    guard count >= 19 else { return nil }

    @inline(__always)
    func digit(_ index: Int) -> Int? {
        let b = bytes[index]
        guard b >= 0x30 && b <= 0x39 else { return nil }
        return Int(b - 0x30)
    }

    @inline(__always)
    func parse2(_ i: Int) -> Int? {
        guard let a = digit(i), let b = digit(i + 1) else { return nil }
        return a * 10 + b
    }

    @inline(__always)
    func parse4(_ i: Int) -> Int? {
        guard let a = digit(i), let b = digit(i + 1), let c = digit(i + 2), let d = digit(i + 3) else {
            return nil
        }
        return a * 1000 + b * 100 + c * 10 + d
    }

    guard bytes[4] == 0x2D, bytes[7] == 0x2D, // '-'
          bytes[10] == 0x54 || bytes[10] == 0x74 || bytes[10] == 0x20, // 'T', 't', ' '
          bytes[13] == 0x3A, bytes[16] == 0x3A, // ':'
          let year = parse4(0),
          let month = parse2(5), (1...12).contains(month),
          let day = parse2(8), (1...31).contains(day),
          let hour = parse2(11), (0...23).contains(hour),
          let minute = parse2(14), (0...59).contains(minute),
          let second = parse2(17), (0...60).contains(second) else {
        return nil
    }

    var idx = 19
    var fractional = 0.0
    if idx < count && bytes[idx] == 0x2E { // '.'
        idx += 1
        var scale = 0.1
        var parsedDigit = false
        while idx < count, let d = digit(idx) {
            parsedDigit = true
            fractional += Double(d) * scale
            scale *= 0.1
            idx += 1
        }
        guard parsedDigit else { return nil }
    }

    var tzOffsetSeconds = 0
    if idx < count {
        let tz = bytes[idx]
        if tz == 0x5A || tz == 0x7A { // 'Z', 'z'
            idx += 1
            guard idx == count else { return nil }
        } else if tz == 0x2B || tz == 0x2D { // '+', '-'
            let sign = (tz == 0x2B) ? 1 : -1
            idx += 1
            guard idx + 2 <= count, let tzHour = parse2(idx), (0...23).contains(tzHour) else {
                return nil
            }
            idx += 2
            var tzMin = 0
            if idx < count {
                if bytes[idx] == 0x3A { idx += 1 }
                guard idx + 2 == count, let m = parse2(idx), (0...59).contains(m) else {
                    return nil
                }
                tzMin = m
                idx += 2
            }
            tzOffsetSeconds = sign * (tzHour * 3600 + tzMin * 60)
        } else {
            return nil
        }
    }

    // Howard Hinnant's civil-from-days inverse (UTC days since 1970-01-01).
    let y = year - (month <= 2 ? 1 : 0)
    let era = (y >= 0 ? y : y - 399) / 400
    let yoe = y - era * 400
    let mAdj = month + (month > 2 ? -3 : 9)
    let doy = (153 * mAdj + 2) / 5 + day - 1
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
    let daysSinceEpoch = Int64(era * 146_097 + doe - 719_468)
    let seconds = daysSinceEpoch * 86_400 + Int64(hour * 3600 + minute * 60 + second - tzOffsetSeconds)
    return Date(timeIntervalSince1970: Double(seconds) + fractional)
}

/// Schwartzian-transform descending sort by `lastPlayedDate`: parses each
/// timestamp once in O(N), falling back to lexicographic order for non-RFC3339 strings.
private func sortByLastPlayedDesc<T>(_ items: [T], dateOf: (T) -> String?) -> [T] {
    guard items.count > 1 else { return items }
    var keyed: [(offset: Int, element: T, raw: String?, parsed: Date?)] = []
    keyed.reserveCapacity(items.count)
    for (offset, element) in items.enumerated() {
        let raw = dateOf(element)
        let nonEmpty = (raw?.isEmpty == false) ? raw : nil
        keyed.append((offset, element, nonEmpty, parseISODate(nonEmpty)))
    }
    keyed.sort { a, b in
        guard let ra = a.raw else {
            return b.raw == nil ? a.offset < b.offset : false
        }
        guard let rb = b.raw else {
            return true
        }
        if let pa = a.parsed, let pb = b.parsed {
            if pa != pb { return pa > pb }
            return a.offset < b.offset
        }
        if ra != rb { return ra > rb }
        return a.offset < b.offset
    }
    return keyed.map(\.element)
}

private func localSubtitle(of item: QueueItem) -> String? {
    var parts: [String] = []
    if let series = item.seriesName, !series.isEmpty, series != item.title {
        parts.append(series)
    }
    if let season = item.seasonNumber, let episode = item.episodeNumber {
        parts.append(String(format: "S%02d · E%02d", season, episode))
    } else if let year = item.year, year > 0 {
        parts.append("\(year)")
    }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
}

private func remoteToUpNext(
    _ scoped: ScopedCatalogItem,
    isNextUp: Bool,
    showSourceBadge: Bool,
    isZh: Bool
) -> UpNextEntry {
    let it = scoped.item
    let hasSeries = it.seriesName?.isEmpty == false
    return UpNextEntry(
        id: "r:\(scoped.uniqueKey)",
        title: hasSeries ? it.seriesName! : it.title,
        isNextUp: isNextUp,
        subtitle: hasSeries
            ? cleanCatalogEpisodeName(it, isZh: isZh)
            : (it.year.flatMap { $0 > 0 ? "\($0)" : nil }),
        badge: formatEpisodeCode(season: it.seasonNumber, episode: it.episodeNumber),
        remainingText: catalogRemainingTextOf(it, isZh: isZh),
        imageUrl: it.stillUrl ?? it.backdropUrl ?? it.posterUrl,
        fallbackImageUrl: it.posterUrl,
        progress: catalogProgressOf(it),
        sourceBadge: showSourceBadge ? scoped.sourceName : nil,
        remote: scoped
    )
}

private func localToUpNext(
    _ item: QueueItem,
    showSourceBadge: Bool,
    isZh: Bool
) -> UpNextEntry {
    UpNextEntry(
        id: "l:\(item.key)",
        title: item.title,
        isNextUp: false,
        subtitle: localSubtitle(of: item),
        badge: formatEpisodeCode(season: item.seasonNumber, episode: item.episodeNumber),
        imageUrl: item.posterUrl,
        sourceBadge: showSourceBadge ? (isZh ? "本地" : "Local") : nil,
        local: item
    )
}
