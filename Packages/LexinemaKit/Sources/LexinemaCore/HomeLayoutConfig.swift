import Foundation

/// Home hero carousel content source.
public enum HomeHeroSource: String, Sendable, CaseIterable {
    case featured = "featured"
    case upNext = "upNext"
    case random = "random"
    case off = "off"

    public var wire: String { rawValue }

    public var label: String {
        let zh = S.currentLanguage == .simplifiedChinese
        switch self {
        case .featured: return zh ? "精选推荐" : "Featured"
        case .upNext: return zh ? "待看优先" : "Up Next"
        case .random: return zh ? "随机发现" : "Random"
        case .off: return zh ? "关闭" : "Off"
        }
    }

    public static func fromWire(_ value: String?) -> HomeHeroSource {
        guard let value, let hit = HomeHeroSource(rawValue: value) else { return .featured }
        return hit
    }
}

/// How the "My Media" library entries are shown on the home screen.
public enum HomeLibraryStyle: String, Sendable, CaseIterable {
    case chips = "chips"
    case cards = "cards"

    public var wire: String { rawValue }

    public var label: String {
        let zh = S.currentLanguage == .simplifiedChinese
        switch self {
        case .chips: return zh ? "紧凑胶囊" : "Compact Chips"
        case .cards: return zh ? "封面大卡" : "Cover Cards"
        }
    }

    public static func fromWire(_ value: String?) -> HomeLibraryStyle {
        guard let value, let hit = HomeLibraryStyle(rawValue: value) else { return .cards }
        return hit
    }
}

/// Home card density.
public enum HomeCardDensity: String, Sendable, CaseIterable {
    case compact = "compact"
    case standard = "standard"
    case comfortable = "comfortable"

    public var wire: String { rawValue }

    public var label: String {
        let zh = S.currentLanguage == .simplifiedChinese
        switch self {
        case .compact: return zh ? "紧凑" : "Compact"
        case .standard: return zh ? "标准" : "Standard"
        case .comfortable: return zh ? "宽松" : "Comfortable"
        }
    }

    /// 16:9 landscape "Up Next / Continue / Next" card width.
    public var landscapeWidth: Double {
        switch self {
        case .compact: return 224.0
        case .standard: return 264.0
        case .comfortable: return 306.0
        }
    }

    public var landscapeShelfHeight: Double { landscapeWidth * 9 / 16 + 60.0 }

    /// 2:3 poster card width.
    public var posterWidth: Double {
        switch self {
        case .compact: return 116.0
        case .standard: return 136.0
        case .comfortable: return 158.0
        }
    }

    public var posterShelfHeight: Double { posterWidth * 1.5 + 52.0 }

    public static func fromWire(_ value: String?) -> HomeCardDensity {
        guard let value, let hit = HomeCardDensity(rawValue: value) else { return .standard }
        return hit
    }
}

/// Ordered home sections.
public enum HomeSectionId: String, Sendable, CaseIterable {
    case libraries = "libraries"
    case upNext = "upNext"
    case latest = "latest"
    case becauseYouWatched = "becauseYouWatched"
    case topRatedUnwatched = "topRatedUnwatched"
    case collections = "collections"
    case randomPicks = "randomPicks"
    case favorites = "favorites"

    public var wire: String { rawValue }

    public var label: String {
        let zh = S.currentLanguage == .simplifiedChinese
        switch self {
        case .libraries: return S.myMedia
        case .upNext: return zh ? "待看 / 继续观看" : "Up Next"
        case .latest: return S.tabRecent
        case .becauseYouWatched: return zh ? "因为你看过" : "Because You Watched"
        case .topRatedUnwatched: return zh ? "高分未看" : "Top Rated Unwatched"
        case .collections: return zh ? "合集与片单" : "Collections"
        case .randomPicks: return zh ? "今天看什么" : "Discover"
        case .favorites: return S.favorites
        }
    }

    public static func tryFromWire(_ value: String?) -> HomeSectionId? {
        guard let value else { return nil }
        return HomeSectionId(rawValue: value)
    }
}

/// Home layout preference (single JSON key `settings.home.layout`).
public struct HomeLayoutConfig: Sendable, Equatable, Hashable {
    public var heroSource: HomeHeroSource
    public var libraryStyle: HomeLibraryStyle
    public var density: HomeCardDensity
    public var mergeUpNext: Bool
    public var groupLatestByLibrary: Bool
    public var sectionOrder: [HomeSectionId]
    public var hiddenSections: Set<HomeSectionId>
    public var showScopeBar: Bool

    public init(
        heroSource: HomeHeroSource = .featured,
        libraryStyle: HomeLibraryStyle = .cards,
        density: HomeCardDensity = .standard,
        mergeUpNext: Bool = true,
        groupLatestByLibrary: Bool = true,
        sectionOrder: [HomeSectionId] = HomeSectionId.allCases,
        hiddenSections: Set<HomeSectionId> = [],
        showScopeBar: Bool = false
    ) {
        self.heroSource = heroSource
        self.libraryStyle = libraryStyle
        self.density = density
        self.mergeUpNext = mergeUpNext
        self.groupLatestByLibrary = groupLatestByLibrary
        self.sectionOrder = sectionOrder
        self.hiddenSections = hiddenSections
        self.showScopeBar = showScopeBar
    }

    public static let defaults = HomeLayoutConfig()

    public func isSectionVisible(_ id: HomeSectionId) -> Bool {
        !hiddenSections.contains(id)
    }

    public var visibleSections: [HomeSectionId] {
        normalizedOrder.filter { !hiddenSections.contains($0) }
    }

    /// Deduplicate and backfill newly added sections so the render list is always complete.
    public var normalizedOrder: [HomeSectionId] {
        var seen = Set<HomeSectionId>()
        var out: [HomeSectionId] = []
        for id in sectionOrder where seen.insert(id).inserted {
            out.append(id)
        }
        for id in HomeSectionId.allCases where seen.insert(id).inserted {
            out.append(id)
        }
        return out
    }

    public func toJson() -> [String: Any] {
        [
            "heroSource": heroSource.wire,
            "libraryStyle": libraryStyle.wire,
            "density": density.wire,
            "mergeUpNext": mergeUpNext,
            "groupLatestByLibrary": groupLatestByLibrary,
            "sectionOrder": normalizedOrder.map(\.wire),
            "showScopeBar": showScopeBar,
            "hiddenSections": HomeSectionId.allCases.filter { hiddenSections.contains($0) }.map(\.wire),
        ]
    }

    /// Encoded JSON with the Dart map's key order.
    public func encode() -> String {
        let order = normalizedOrder.map { "\"\($0.wire)\"" }.joined(separator: ",")
        let hidden = HomeSectionId.allCases.filter { hiddenSections.contains($0) }
            .map { "\"\($0.wire)\"" }.joined(separator: ",")
        var out = "{"
        out += "\"heroSource\":\"\(heroSource.wire)\","
        out += "\"libraryStyle\":\"\(libraryStyle.wire)\","
        out += "\"density\":\"\(density.wire)\","
        out += "\"mergeUpNext\":\(mergeUpNext),"
        out += "\"groupLatestByLibrary\":\(groupLatestByLibrary),"
        out += "\"sectionOrder\":[\(order)],"
        out += "\"showScopeBar\":\(showScopeBar),"
        out += "\"hiddenSections\":[\(hidden)]"
        out += "}"
        return out
    }

    /// Tolerant decode: non-object JSON / garbage returns `.defaults`; unknown
    /// section ids are ignored; duplicates collapse; missing sections backfill.
    public static func decode(_ raw: String?) -> HomeLayoutConfig {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .defaults
        }
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let map = object as? [String: Any] else {
            return .defaults
        }

        var order: [HomeSectionId] = []
        var seen = Set<HomeSectionId>()
        if let orderRaw = map["sectionOrder"] as? [Any] {
            for entry in orderRaw {
                guard let id = HomeSectionId.tryFromWire(dartString(entry)) else { continue }
                if seen.insert(id).inserted { order.append(id) }
            }
        }
        for id in HomeSectionId.allCases where seen.insert(id).inserted {
            order.append(id)
        }

        var hidden = Set<HomeSectionId>()
        if let hiddenRaw = map["hiddenSections"] as? [Any] {
            for entry in hiddenRaw {
                if let id = HomeSectionId.tryFromWire(dartString(entry)) { hidden.insert(id) }
            }
        }

        return HomeLayoutConfig(
            heroSource: HomeHeroSource.fromWire(dartString(map["heroSource"])),
            libraryStyle: HomeLibraryStyle.fromWire(dartString(map["libraryStyle"])),
            density: HomeCardDensity.fromWire(dartString(map["density"])),
            mergeUpNext: strictBool(map["mergeUpNext"]) ?? true,
            groupLatestByLibrary: strictBool(map["groupLatestByLibrary"]) ?? true,
            sectionOrder: order,
            hiddenSections: hidden,
            showScopeBar: strictBool(map["showScopeBar"]) ?? false
        )
    }

    public func copyWith(
        heroSource: HomeHeroSource? = nil,
        libraryStyle: HomeLibraryStyle? = nil,
        density: HomeCardDensity? = nil,
        mergeUpNext: Bool? = nil,
        groupLatestByLibrary: Bool? = nil,
        sectionOrder: [HomeSectionId]? = nil,
        hiddenSections: Set<HomeSectionId>? = nil,
        showScopeBar: Bool? = nil
    ) -> HomeLayoutConfig {
        HomeLayoutConfig(
            heroSource: heroSource ?? self.heroSource,
            libraryStyle: libraryStyle ?? self.libraryStyle,
            density: density ?? self.density,
            mergeUpNext: mergeUpNext ?? self.mergeUpNext,
            groupLatestByLibrary: groupLatestByLibrary ?? self.groupLatestByLibrary,
            sectionOrder: sectionOrder ?? self.sectionOrder,
            hiddenSections: hiddenSections ?? self.hiddenSections,
            showScopeBar: showScopeBar ?? self.showScopeBar
        )
    }

    /// Equality follows the Dart `==`: order compares `normalizedOrder` and
    /// the hidden set compares by value.
    public static func == (lhs: HomeLayoutConfig, rhs: HomeLayoutConfig) -> Bool {
        lhs.heroSource == rhs.heroSource
            && lhs.libraryStyle == rhs.libraryStyle
            && lhs.density == rhs.density
            && lhs.mergeUpNext == rhs.mergeUpNext
            && lhs.groupLatestByLibrary == rhs.groupLatestByLibrary
            && lhs.normalizedOrder == rhs.normalizedOrder
            && lhs.hiddenSections == rhs.hiddenSections
            && lhs.showScopeBar == rhs.showScopeBar
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(heroSource)
        hasher.combine(libraryStyle)
        hasher.combine(density)
        hasher.combine(mergeUpNext)
        hasher.combine(groupLatestByLibrary)
        hasher.combine(normalizedOrder)
        hasher.combine(hiddenSections)
        hasher.combine(showScopeBar)
    }
}

/// Dart's `value?.toString()` for JSON scalars: strings as-is, numbers and
/// bools stringified, everything else nil.
private func dartString(_ value: Any?) -> String? {
    switch value {
    case let s as String: return s
    case let n as NSNumber:
        if n === kCFBooleanTrue || n === kCFBooleanFalse { return n.boolValue ? "true" : "false" }
        return n.stringValue
    default: return nil
    }
}
