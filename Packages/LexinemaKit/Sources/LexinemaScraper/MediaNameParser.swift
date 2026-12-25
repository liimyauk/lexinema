import Foundation

/// Parsed media name produced by `parseMediaPath(_:options:)` / `parseMediaName(_:)`
/// (port of `lib/scraper/media_name_parser.dart`).
public struct ParsedMediaName: Sendable, Equatable, Hashable {
    public let title: String
    public let year: Int?
    /// Non-`nil` for episodes (`0` = Specials).
    public let season: Int?
    public let episode: Int?
    public let endingEpisode: Int?

    public init(
        title: String,
        year: Int? = nil,
        season: Int? = nil,
        episode: Int? = nil,
        endingEpisode: Int? = nil
    ) {
        self.title = title
        self.year = year
        self.season = season
        self.episode = episode
        self.endingEpisode = endingEpisode
    }

    public var isEpisode: Bool { episode != nil }
}

private let seasonLikeRegex = try! NSRegularExpression(
    pattern: #"^(?:[s](?:eason)?[\. _\-]*[0-9]+|第\s*[0-9]+\s*季)$"#,
    options: [.caseInsensitive]
)

private let seasonNumberRegex = try! NSRegularExpression(
    pattern: #"^(?:[s](?:eason)?[\. _\-]*([0-9]+)|第\s*([0-9]+)\s*季)$"#,
    options: [.caseInsensitive]
)

/// Parses a full media path (with parent directories contributing series/season context).
public func parseMediaPath(_ path: String, options: NamingOptions = NamingOptions()) -> ParsedMediaName {
    if let episode = parseEpisodePath(path) {
        let seriesName = episode.seriesName ?? seriesFromFolders(path: path, options: options)
        let cleaned = cleanString(normalizeSeparators(seriesName))
        let season = episode.seasonNumber
            ?? seasonFromFolders(path: path, options: options)
            ?? (hasSpecialsSegment(path: path, options: options) ? 0 : 1)
        let finalTitle = cleaned.name.isEmpty
            ? seriesName.trimmingCharacters(in: .whitespacesAndNewlines)
            : cleaned.name
        return ParsedMediaName(
            title: finalTitle,
            year: cleaned.year,
            season: season,
            episode: episode.episodeNumber,
            endingEpisode: episode.endingEpisodeNumber
        )
    }

    let stem = basenameWithoutExtension(path)
    let cleaned = cleanString(normalizeSeparators(stem))
    return ParsedMediaName(title: cleaned.name, year: cleaned.year)
}

/// Parses a bare file name (equivalent to `parseMediaPath("/\(fileName)")`).
public func parseMediaName(_ fileName: String) -> ParsedMediaName {
    parseMediaPath("/\(fileName)")
}

// MARK: - Helpers

private func seriesFromFolders(path: String, options: NamingOptions) -> String {
    var folder = parentPath(path)
    for _ in 0..<3 where !folder.isEmpty {
        let name = lastSegment(folder)
        if name.isEmpty { break }
        if isSeasonLikeFolder(name, options: options) {
            folder = parentPath(folder)
            continue
        }
        if let stripped = stripSeasonFolder(name, options: options), !stripped.isEmpty {
            return stripped
        }
        return name
    }
    return lastSegment(parentPath(path))
}

private func isSeasonLikeFolder(_ name: String, options: NamingOptions) -> Bool {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.lowercased() == options.specialsFolderName.lowercased() { return true }
    let full = NSRange(location: 0, length: (trimmed as NSString).length)
    return seasonLikeRegex.firstMatch(in: trimmed, range: full) != nil
}

private func seasonFromFolders(path: String, options: NamingOptions) -> Int? {
    let name = lastSegment(parentPath(path)).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { return nil }
    if name.lowercased() == options.specialsFolderName.lowercased() { return 0 }
    let ns = name as NSString
    let full = NSRange(location: 0, length: ns.length)
    guard let match = seasonNumberRegex.firstMatch(in: name, range: full) else { return nil }
    let r1 = match.range(at: 1)
    if r1.location != NSNotFound, let value = Int(ns.substring(with: r1)) { return value }
    let r2 = match.range(at: 2)
    if r2.location != NSNotFound, let value = Int(ns.substring(with: r2)) { return value }
    return nil
}

private func stripSeasonFolder(_ folderName: String, options: NamingOptions) -> String? {
    let ns = folderName as NSString
    let full = NSRange(location: 0, length: ns.length)
    for expression in options.seasonExpressions {
        guard let regex = try? NSRegularExpression(pattern: expression),
              let match = regex.firstMatch(in: folderName, range: full) else {
            continue
        }
        let range = match.range(withName: "seriesname")
        if range.location != NSNotFound {
            return ns.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
    return nil
}

private func hasSpecialsSegment(path: String, options: NamingOptions) -> Bool {
    let target = options.specialsFolderName.lowercased()
    return path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).contains {
        $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == target
    }
}

private func normalizeSeparators(_ input: String) -> String {
    input
        .replacingOccurrences(of: ".", with: " ")
        .replacingOccurrences(of: "_", with: " ")
        .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

private func basenameWithoutExtension(_ path: String) -> String {
    let base = lastSegment(path)
    guard let dot = base.lastIndex(of: "."), dot > base.startIndex else {
        return base
    }
    return String(base[..<dot])
}

private func lastSegment(_ path: String) -> String {
    let parts = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).filter { !$0.isEmpty }
    return parts.last.map(String.init) ?? ""
}

private func parentPath(_ path: String) -> String {
    guard let idx = path.lastIndex(where: { $0 == "/" || $0 == "\\" }) else {
        return ""
    }
    if idx == path.startIndex { return "" }
    return String(path[..<idx])
}
