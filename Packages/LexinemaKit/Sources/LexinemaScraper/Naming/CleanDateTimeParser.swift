import Foundation

/// Parsed calendar date extracted from a media name (port of `lib/scraper/naming/clean_date_time_parser.dart`).
public struct CleanDateTime: Sendable, Equatable, Hashable {
    public let year: Int
    public let month: Int
    public let day: Int

    public init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }
}

private let dateTimeRegexes: [NSRegularExpression] = [
    try! NSRegularExpression(pattern: #"(?<year>[0-9]{4})[._ -](?<month>[0-9]{2})[._ -](?<day>[0-9]{2})"#),
    try! NSRegularExpression(pattern: #"(?<day>[0-9]{2})[._ -](?<month>[0-9]{2})[._ -](?<year>[0-9]{4})"#),
]

/// Extracts a `YYYY-MM-DD` or `DD-MM-YYYY` calendar date from `input`.
public func cleanDateTime(_ input: String) -> CleanDateTime? {
    let ns = input as NSString
    let full = NSRange(location: 0, length: ns.length)
    for regex in dateTimeRegexes {
        guard let match = regex.firstMatch(in: input, range: full) else { continue }
        let yRange = match.range(withName: "year")
        let mRange = match.range(withName: "month")
        let dRange = match.range(withName: "day")
        guard yRange.location != NSNotFound,
              mRange.location != NSNotFound,
              dRange.location != NSNotFound,
              let year = Int(ns.substring(with: yRange)),
              let month = Int(ns.substring(with: mRange)),
              let day = Int(ns.substring(with: dRange)) else {
            continue
        }
        return CleanDateTime(year: year, month: month, day: day)
    }
    return nil
}
