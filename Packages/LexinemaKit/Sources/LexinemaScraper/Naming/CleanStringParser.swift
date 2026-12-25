import Foundation

/// Parsed title and optional release year (port of `lib/scraper/naming/clean_string_parser.dart`).
public struct CleanStringResult: Sendable, Equatable, Hashable {
    public let name: String
    public let year: Int?

    public init(name: String, year: Int? = nil) {
        self.name = name
        self.year = year
    }
}

private let cleanStringRegexes: [NSRegularExpression] = [
    try! NSRegularExpression(
        pattern: #"(.+[^_,\.\(\)\[\]\-])[ _\.\(\)\[\]\-]+(19[0-9]{2}|20[0-9]{2})(?![0-9]+|\W[0-9]{2}\W[0-9]{2})([ _,\.\(\)\[\]\-][^0-9]|).*(19[0-9]{2}|20[0-9]{2})*"#
    ),
    try! NSRegularExpression(
        pattern: #"(.+[^_,\.\(\)\[\]\-])[_\.\(\)\[\]\-](19[0-9]{2}|20[0-9]{2})(?![0-9]+|\W[0-9]{2}\W[0-9]{2})([ _,\.\(\)\[\]\-][^0-9]|).*(19[0-9]{2}|20[0-9]{2})*"#
    ),
]

/// Separates title and release year from a cleaned media string (Jellyfin semantics).
public func cleanString(_ input: String) -> CleanStringResult {
    let ns = input as NSString
    let full = NSRange(location: 0, length: ns.length)
    for regex in cleanStringRegexes {
        guard let match = regex.firstMatch(in: input, range: full) else { continue }
        let nameRange = match.range(at: 1)
        let yearRange = match.range(at: 2)
        guard nameRange.location != NSNotFound else { continue }
        let name = ns.substring(with: nameRange).trimmingCharacters(in: .whitespacesAndNewlines)
        let year = yearRange.location != NSNotFound ? Int(ns.substring(with: yearRange)) : nil
        if !name.isEmpty {
            return CleanStringResult(name: name, year: year)
        }
    }
    return CleanStringResult(name: input.trimmingCharacters(in: .whitespacesAndNewlines))
}
