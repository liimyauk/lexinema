import Foundation

/// Parsed episode path components (port of `lib/scraper/naming/episode_path_parser.dart`).
public struct EpisodePathParserResult: Sendable, Equatable, Hashable {
    public let seriesName: String?
    /// `nil` when the matched pattern carries no season number.
    public let seasonNumber: Int?
    public let episodeNumber: Int
    public let endingEpisodeNumber: Int?

    public init(
        seriesName: String? = nil,
        seasonNumber: Int? = nil,
        episodeNumber: Int,
        endingEpisodeNumber: Int? = nil
    ) {
        self.seriesName = seriesName
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.endingEpisodeNumber = endingEpisodeNumber
    }
}

private let episodeExpressions: [String] = [
    // ---- Series + S01E02 / 1x02 / S1.E2 (highest priority) ----
    #".*(\\|/)(?<seriesname>((?![sS]?[0-9]{1,4}[xX][0-9]{1,3})[^\\/])*)?([sS]?(?<seasonnumber>[0-9]{1,4})[xX](?<epnumber>[0-9]{1,3}))(-[xX]?[eE]?(?<endingepnumber>[0-9]{1,3}))+[^\\/]*$"#,
    #".*(\\|/)(?<seriesname>((?![sS]?[0-9]{1,4}[xX][0-9]{1,3})[^\\/])*)?([sS]?(?<seasonnumber>[0-9]{1,4})[xX](?<epnumber>[0-9]{1,3}))((-| - )?[xXeE](?<endingepnumber>[0-9]{1,3}))+[^\\/]*$"#,
    #".*(\\|/)(?<seriesname>((?![sS]?[0-9]{1,4}[xX][0-9]{1,3})[^\\/])*)?([sS]?(?<seasonnumber>[0-9]{1,4})[xX](?<epnumber>[0-9]{1,3}))((-| - )[0-9]{1,4}[xX][eE](?<endingepnumber>[0-9]{1,3}))+[^\\/]*$"#,
    #".*(\\|/)(?<seriesname>((?![sS]?[0-9]{1,4}[xX][0-9]{1,3})[^\\/])*)?([sS]?(?<seasonnumber>[0-9]{1,4})[xX](?<epnumber>[0-9]+))[^\\/]*$"#,
    #".*(\\|/)(?<seriesname>[^\\/]*)[sS](?<seasonnumber>[0-9]{1,4})[xX\.]?[eE](?<epnumber>[0-9]{1,3})(-[xX]?[eE]?(?<endingepnumber>[0-9]{1,3}))+[^\\/]*$"#,
    #".*(\\|/)(?<seriesname>[^\\/]*)[sS](?<seasonnumber>[0-9]{1,4})[xX\.]?[eE](?<epnumber>[0-9]{1,3})((-| - )?[xXeE](?<endingepnumber>[0-9]{1,3}))+[^\\/]*$"#,
    #".*(\\|/)(?<seriesname>[^\\/]*)[sS](?<seasonnumber>[0-9]{1,4})[xX\.]?[eE](?<epnumber>[0-9]+)[^\\/]*$"#,
    #".*(\\|/)[sS]?(?<seasonnumber>[0-9]{1,4})[xX](?<epnumber>[0-9]{1,3})(-[xE]?[eE]?(?<endingepnumber>[0-9]{1,3}))+[^\\/]*$"#,
    #".*(\\|/)[sS]?(?<seasonnumber>[0-9]{1,4})[xX](?<epnumber>[0-9]{1,3})((-| - )?[xXeE](?<endingepnumber>[0-9]{1,3}))+[^\\/]*$"#,
    #".*(\\|/)[sS]?(?<seasonnumber>[0-9]{1,4})[xX](?<epnumber>[0-9]{1,3})((-| - )[0-9]{1,4}[eExX](?<endingepnumber>[0-9]{1,3}))+[^\\/]*$"#,
    #".*(\\|/)[sS]?(?<seasonnumber>[0-9]{1,4})[xX](?<epnumber>[0-9]{1,3})((-| - )[0-9]{1,4}[xX][eE](?<endingepnumber>[0-9]{1,3}))+[^\\/]*$"#,
    #".*(\\|/)[sS]?(?<seasonnumber>[0-9]+)[xX](?<epnumber>[0-9]+)[^\\/]*$"#,
    #".*(\\|/)[sS](?<seasonnumber>[0-9]+)[xX]?[eE](?<epnumber>[0-9]+)[^\\/]*$"#,
    // ---- Natural language ("Season 1 Episode 2") & Chinese episode markers ----
    #".*[\\/]((?<seriesname>[^\\/]+?)\s)?[Ss](?:eason)?\s*(?<seasonnumber>[0-9]+)\s+[Ee](?:pisode)?\s*(?<epnumber>[0-9]+).*$"#,
    #".*[\\/](?<seriesname>.*?)[Ss](?<seasonnumber>[0-9]+)[\[\] ._-]*[Ee](?<epnumber>[0-9]+)([^\\/]*)$"#,
    #".*[\\/](?<seriesname>[^\\/]+?)?[\s._-]*第\s*(?<seasonnumber>[0-9]+)\s*季[\s._-]*第\s*(?<epnumber>[0-9]+)\s*(?:[-~～至]\s*(?:第\s*)?(?<endingepnumber>[0-9]+)\s*)?[集话話].*$"#,
    #".*[\\/](?<seriesname>[^\\/]+?)?[\s._-]*第\s*(?<epnumber>[0-9]+)\s*(?:[-~～至]\s*(?:第\s*)?(?<endingepnumber>[0-9]+)\s*)?[集话話].*$"#,
    #".*[\\/](?<seriesname>[^\\/]+?)[\s_]+-[\s_]+(?<epnumber>[0-9]+)[\s_]*(?:\[.*?\]|\(.*?\))*[\s_]*(?:\.\w+)?$"#,
    #".*[\\/]?(?:\[.*?\])+.*?(?<seriesname>[-\w\s]+?)[\s_]*-[\s_]*(?<epnumber>[0-9]+).*$"#,
    // ---- Bare episode numbers (no season) ----
    #".*(\\|/)(?<epnumber>[0-9]{1,3})(-(?<endingepnumber>[0-9]{2,3}))*\.[^\\/]+$"#,
    #".*(\\|/)(?<epnumber>[0-9]{1,3})(-(?<endingepnumber>[0-9]{2,3}))*\s?-\s?[^\\/]*$"#,
    #".*[\\/](?<epnumber>[0-9]+)(-(?<endingepnumber>[0-9]+))*\.\w+$"#,
    #".*[\\/][^\\/]* - (?<epnumber>[0-9]{1,3})(-(?<endingepnumber>[0-9]{2,3}))*[^\\/]*$"#,
    #".*[\\/](?![Ee]pisode)(?<seriesname>[\w\s]+?)\s(?<epnumber>[0-9]{1,4})(-(?<endingepnumber>[0-9]{2,4}))*[^\\/x]*$"#,
    // ---- "[Group] Show [12]" ----
    #"(?:.*[\\/])?(?:\[(?:[^\]]+)\]\s*)?(?<seriesname>\[[^\]]+\]|[^\\/\[\]]+)\s*\[(?<epnumber>[0-9]+)\]"#,
]

private let compiledEpisodeRegexes: [NSRegularExpression] = episodeExpressions.map {
    try! NSRegularExpression(pattern: $0)
}

/// Parses a full media path against Jellyfin-equivalent episode path expressions.
public func parseEpisodePath(_ path: String) -> EpisodePathParserResult? {
    let ns = path as NSString
    let full = NSRange(location: 0, length: ns.length)

    for regex in compiledEpisodeRegexes {
        guard let match = regex.firstMatch(in: path, range: full) else { continue }
        guard let epStr = namedGroup("epnumber", in: match, ns: ns),
              let episode = Int(epStr) else {
            continue
        }
        let season = namedGroup("seasonnumber", in: match, ns: ns).flatMap { Int($0) }
        // Bare 4-digit numbers in 1900...2099 are typically movie years (e.g. `1917.mkv`, `Blade Runner 2049.mkv`).
        if season == nil && episode >= 1900 && episode <= 2099 { continue }

        let seriesRaw = namedGroup("seriesname", in: match, ns: ns)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let seriesName = (seriesRaw?.isEmpty == false) ? seriesRaw : nil
        let ending = namedGroup("endingepnumber", in: match, ns: ns).flatMap { Int($0) }

        return EpisodePathParserResult(
            seriesName: seriesName,
            seasonNumber: season,
            episodeNumber: episode,
            endingEpisodeNumber: ending
        )
    }
    return nil
}

private func namedGroup(_ name: String, in match: NSTextCheckingResult, ns: NSString) -> String? {
    let range = match.range(withName: name)
    guard range.location != NSNotFound else { return nil }
    return ns.substring(with: range)
}
