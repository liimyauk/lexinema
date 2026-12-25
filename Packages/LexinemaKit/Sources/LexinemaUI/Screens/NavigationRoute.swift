import Foundation
import LexinemaCore
import LexinemaDatabase
import LexinemaSources
import LexinemaState
import SwiftUI

// MARK: - Sidebar & Stack Navigation Routes

/// Top-level sidebar selection inside `AppShellView`.
public enum SidebarSelection: Hashable, Sendable {
    case home
    case videos
    case favorites
    case search
    case serversManage
    case filesManage
    case server(sourceId: String)
    case serverLibrary(sourceId: String, viewId: String)
    case fileSource(sourceId: String)

    public var branchKey: String {
        switch self {
        case .home: return "home"
        case .videos: return "videos"
        case .favorites: return "favorites"
        case .search: return "search"
        case .serversManage: return "serversManage"
        case .filesManage: return "filesManage"
        case .server(let id): return "server:\(id)"
        case .serverLibrary(let sourceId, let viewId): return "serverLibrary:\(sourceId):\(viewId)"
        case .fileSource(let id): return "fileSource:\(id)"
        }
    }

    public static func from(sidebarIdentifier: String) -> SidebarSelection? {
        switch sidebarIdentifier {
        case "home": return .home
        case "videos": return .videos
        case "favorites": return .favorites
        case "search": return .search
        case "servers", "serversManage": return .serversManage
        case "files", "filesManage": return .filesManage
        default:
            if sidebarIdentifier.hasPrefix("serverLibrary:") {
                let rest = String(sidebarIdentifier.dropFirst("serverLibrary:".count))
                guard let sep = rest.firstIndex(of: ":") else { return nil }
                let sourceId = String(rest[..<sep])
                let viewId = String(rest[rest.index(after: sep)...])
                guard !sourceId.isEmpty, !viewId.isEmpty else { return nil }
                return .serverLibrary(sourceId: sourceId, viewId: viewId)
            }
            if sidebarIdentifier.hasPrefix("server:") {
                let id = String(sidebarIdentifier.dropFirst("server:".count))
                return id.isEmpty ? nil : .server(sourceId: id)
            }
            if sidebarIdentifier.hasPrefix("file:") {
                let id = String(sidebarIdentifier.dropFirst("file:".count))
                return id.isEmpty ? nil : .fileSource(sourceId: id)
            }
            return nil
        }
    }
}

/// Shared SF Symbol mapping for media server library collection types.
public enum LibraryDisplayHelpers {
    public static func symbol(for collectionType: String?) -> String {
        switch collectionType?.lowercased() {
        case "movies": return "film"
        case "tvshows": return "tv"
        case "music": return "music.note"
        case "homevideos", "photos": return "photo.on.rectangle"
        case "boxsets": return "rectangle.stack"
        default: return "folder"
        }
    }
}

/// Content-area `NavigationStack` destination inside each top-level branch.
public enum MainNavigationDestination: Hashable, Sendable {
    case library(sourceId: String, view: CatalogView?, parentId: String?, parentTitle: String?)
    case mediaDetail(sourceId: String, item: CatalogItem)
    case localMediaDetail(entryId: Int)
    case person(sourceId: String, person: CatalogPerson)
    case sectionItems(title: String, items: [CatalogItem], sourceId: String)
    case browse(sourceId: String, path: String)
}

// MARK: - Sources Scope, Sort, Icons & Validation

/// Scope for `SourcesView` matching original `SourceScope`.
public enum SourceScope: String, Sendable, CaseIterable, Hashable {
    case servers
    case files
}

public enum SourceSort: String, Sendable, CaseIterable, Hashable {
    case added
    case name
}

public enum SourceDisplayHelpers {
    public static func addKinds(for scope: SourceScope) -> [SourceKind] {
        switch scope {
        case .servers:
            return [.emby, .jellyfin, .plex]
        case .files:
            return [.local, .smb, .ftp, .webdav, .nfs]
        }
    }

    public static func matchesScope(_ config: SourceConfig, scope: SourceScope) -> Bool {
        scope == .servers ? config.kind.isServer : config.kind.isFile
    }

    public static func sorted(_ sources: [SourceConfig], by sort: SourceSort) -> [SourceConfig] {
        switch sort {
        case .added:
            return sources
        case .name:
            return sources.sorted {
                $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
        }
    }

    public static let customIconChoices: [(key: String, symbol: String, label: String)] = [
        ("dns", "server.rack", "Server"),
        ("cloud", "cloud.fill", "Cloud"),
        ("home", "house.fill", "Home"),
        ("tv", "tv.fill", "TV"),
        ("movie", "film.fill", "Movie"),
        ("storage", "externaldrive.fill", "Storage"),
        ("public", "globe", "Network"),
        ("rocket", "paperplane.fill", "Fast"),
        ("star", "star.fill", "Star"),
        ("favorite", "heart.fill", "Favorite"),
        ("bolt", "bolt.fill", "Bolt"),
        ("folder", "folder.fill", "Folder"),
    ]

    public static func systemSymbol(for config: SourceConfig) -> String {
        if let customKey = config.extra["customIcon"],
           let match = customIconChoices.first(where: { $0.key == customKey }) {
            return match.symbol
        }
        switch config.kind {
        case .local: return "folder.fill"
        case .emby, .jellyfin, .plex: return "server.rack"
        case .smb, .nfs, .ftp, .webdav: return "externaldrive.connected.to.line.below"
        case .remoteFiles: return "cloud.fill"
        }
    }

    /// Reads comma/newline or JSON-array encoded notes from `config.extra["notes"]`.
    public static func notes(of config: SourceConfig) -> [String] {
        guard let raw = config.extra["notes"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return []
        }
        if raw.hasPrefix("["),
           let data = raw.data(using: .utf8),
           let array = try? JSONSerialization.jsonObject(with: data) as? [Any] {
            return array.map { "\($0)".trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        return raw.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    public static func encodeNotes(_ notes: [String]) -> String {
        let cleaned = notes.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleaned.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: cleaned),
              let text = String(data: data, encoding: .utf8) else {
            return ""
        }
        return text
    }

    public static func looksLikeAddress(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(" ") else { return false }
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            return trimmed.count > "http://".count
        }
        let pattern = #"^[A-Za-z0-9._:\-\[\]]+(:\d+)?(/[A-Za-z0-9._\-/]*)?$"#
        return trimmed.range(of: pattern, options: .regularExpression) != nil
    }

    public static func validateDraft(
        kind: SourceKind,
        address: String,
        share: String = "",
        exportPath: String = "",
        port: String = ""
    ) -> String? {
        let trimmedAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .local:
            return trimmedAddress.isEmpty ? S.chooseFolder : nil
        case .plex:
            return nil
        case .emby, .jellyfin, .webdav:
            if trimmedAddress.isEmpty { return S.fieldRequired }
            return looksLikeAddress(trimmedAddress) ? nil : S.invalidAddress
        case .smb:
            if trimmedAddress.isEmpty { return S.fieldRequired }
            return share.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? S.fieldRequired : nil
        case .nfs:
            if trimmedAddress.isEmpty { return S.fieldRequired }
            return exportPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? S.fieldRequired : nil
        case .ftp:
            if trimmedAddress.isEmpty { return S.fieldRequired }
            return Int(port.trimmingCharacters(in: .whitespacesAndNewlines)) == nil ? S.invalidPort : nil
        case .remoteFiles:
            return nil
        }
    }
}

// MARK: - Library Sort Persistence

public enum LibrarySortOption {
    public static let dimensions: [String] = [
        "SortName",
        "DateCreated",
        "DateLastContentAdded",
        "PremiereDate",
        "ProductionYear",
        "CommunityRating",
        "CriticRating",
        "Runtime",
        "Random",
    ]

    public static func label(for wire: String, isZh: Bool = S.currentLanguage == .simplifiedChinese) -> String {
        switch wire {
        case "DateCreated": return S.sortDateAdded
        case "DateLastContentAdded": return isZh ? "最新一集加入日期" : "Date Last Episode Added"
        case "PremiereDate": return S.sortReleaseDate
        case "ProductionYear": return S.sortYearLabel
        case "CommunityRating": return S.sortCommunityRating
        case "CriticRating": return S.sortCriticRating
        case "Runtime": return S.sortRuntime
        case "Random": return S.sortRandom
        default: return S.sortNameLabel
        }
    }

    public static func sortKey(for viewId: String) -> String {
        "library-sort-\(viewId)"
    }

    public static func ascendingKey(for viewId: String) -> String {
        "library-sort-ascending-\(viewId)"
    }

    public static func defaultQuery(for view: CatalogView?) -> CatalogQuery {
        let type = view?.collectionType?.lowercased()
        if type == "tvshows" {
            return CatalogQuery(sortBy: "DateLastContentAdded", ascending: false)
        }
        if type == "movies" {
            return CatalogQuery(sortBy: "DateCreated", ascending: false)
        }
        return CatalogQuery(sortBy: "SortName", ascending: true)
    }

    public static func loadQuery(from store: SettingsStore, view: CatalogView?) -> CatalogQuery {
        guard let viewId = view?.id, !viewId.isEmpty else {
            return CatalogQuery(sortBy: "SortName", ascending: true)
        }
        let defaults = defaultQuery(for: view)
        let rawSort = store.raw(sortKey(for: viewId)) as? String
        let resolvedSort = rawSort.flatMap { dimensions.contains($0) ? $0 : nil } ?? defaults.sortBy

        let ascending: Bool
        if let rawAsc = store.raw(ascendingKey(for: viewId)) {
            if let boolVal = rawAsc as? Bool {
                ascending = boolVal
            } else if let numVal = rawAsc as? NSNumber {
                ascending = numVal.boolValue
            } else if let strVal = rawAsc as? String {
                ascending = strVal.lowercased() != "false" && strVal != "0"
            } else {
                ascending = defaults.ascending
            }
        } else {
            ascending = defaults.ascending
        }

        return CatalogQuery(sortBy: resolvedSort, ascending: ascending)
    }

    public static func saveQuery(_ query: CatalogQuery, to store: SettingsStore, viewId: String) async {
        guard !viewId.isEmpty else { return }
        await store.setValue(sortKey(for: viewId), query.sortBy)
        await store.setValue(ascendingKey(for: viewId), query.ascending)
    }
}

// MARK: - Favorites Filter Helpers

public enum FavoriteTab: Int, CaseIterable, Sendable {
    case all
    case movies
    case shows
    case episodes
    case files

    public var label: String {
        switch self {
        case .all: return S.tabAll
        case .movies: return S.tabMovies
        case .shows: return S.tabShows
        case .episodes: return S.episodesLabel
        case .files: return S.files
        }
    }

    public func matches(entryKind: String?, sourceType: String?) -> Bool {
        let kind = (entryKind ?? "").lowercased()
        let isFile = sourceType.map { SourceKind.fromString($0).isFile } ?? false
        switch self {
        case .all: return true
        case .movies: return kind == "movie" && !isFile
        case .shows: return kind == "series"
        case .episodes: return kind == "episode"
        case .files: return isFile
        }
    }
}

// MARK: - Small Shared View Helper

public extension View {
    func lexinemaCircleButtonSurface(theme: LexTheme, active: Bool = false) -> some View {
        background(
            Circle()
                .fill(active ? theme.accent.opacity(0.16) : (theme.isClassic ? theme.palette.card : theme.glassSurface))
                .overlay(
                    Circle().strokeBorder(
                        active ? theme.accent.opacity(0.5) : (theme.isClassic ? theme.palette.divider : theme.glassBorder),
                        lineWidth: theme.isClassic ? 1.0 : 0.5
                    )
                )
        )
    }
}
