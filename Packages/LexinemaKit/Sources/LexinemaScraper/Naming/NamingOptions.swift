import Foundation

/// Naming parser options (port of `lib/scraper/naming/naming_options.dart`).
public struct NamingOptions: Sendable, Equatable {
    public let seasonExpressions: [String]
    public let specialsFolderName: String

    public init(
        seasonExpressions: [String] = NamingOptions.defaultSeasonExpressions,
        specialsFolderName: String = "specials"
    ) {
        self.seasonExpressions = seasonExpressions
        self.specialsFolderName = specialsFolderName
    }

    public static let defaultSeasonExpressions: [String] = [
        #"(?:.*[\\/])?(?<seriesname>.+)[\. _\-]+[sS](eason)?[\. _\-]*(?<seasonnumber>[0-9]+)"#,
        #"(?:.*[\\/])?(?<seriesname>.+)/[Ss](eason)?[\. _\-]*(?<seasonnumber>[0-9]+)"#,
        #"(?:.*[\\/])?(?<seriesname>.+)[\. _\-]+第\s*(?<seasonnumber>[0-9]+)\s*季"#,
    ]
}
