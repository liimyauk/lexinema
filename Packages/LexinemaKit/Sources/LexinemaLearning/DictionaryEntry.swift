import Foundation
import LexinemaCore

/// One phonetic entry from Bing Dictionary (port of `lib/learning/dictionary_entry.dart`).
public struct DictionaryPhonetic: Codable, Sendable, Equatable, Hashable {
    /// Source label (`"英"` / `"美"` or `""`).
    public var label: String
    /// Phonetic transcription without surrounding slashes/brackets.
    public var value: String

    public init(label: String, value: String) {
        self.label = label
        self.value = value
    }

    /// Localized display label (`UK` / `US` in English, `英` / `美` in Chinese).
    public var displayLabel: String {
        switch label {
        case "英": return S.phoneticUk
        case "美": return S.phoneticUs
        default: return label
        }
    }
}

/// Part-of-speech definition group.
public struct DictionaryDefinition: Codable, Sendable, Equatable, Hashable {
    public var pos: String
    public var meanings: [String]

    public init(pos: String, meanings: [String]) {
        self.pos = pos
        self.meanings = meanings
    }
}

/// Example sentence with optional translation.
public struct DictionaryExample: Codable, Sendable, Equatable, Hashable {
    public var text: String
    public var translation: String?

    public init(text: String, translation: String? = nil) {
        self.text = text
        self.translation = translation
    }
}

/// Dictionary lookup result persisted in `dictionary_cache.entry_json`.
public struct DictionaryEntry: Codable, Sendable, Equatable, Hashable {
    public var word: String
    public var pronunciation: String?
    public var phonetics: [DictionaryPhonetic]
    public var definitions: [DictionaryDefinition]
    public var examples: [DictionaryExample]
    public var usAudioUrl: String?
    public var ukAudioUrl: String?

    public init(
        word: String,
        pronunciation: String? = nil,
        phonetics: [DictionaryPhonetic] = [],
        definitions: [DictionaryDefinition] = [],
        examples: [DictionaryExample] = [],
        usAudioUrl: String? = nil,
        ukAudioUrl: String? = nil
    ) {
        self.word = word
        self.pronunciation = pronunciation
        self.phonetics = phonetics
        self.definitions = definitions
        self.examples = examples
        self.usAudioUrl = usAudioUrl
        self.ukAudioUrl = ukAudioUrl
    }

    public var isEmpty: Bool { word.isEmpty }

    public var hasContent: Bool {
        !phonetics.isEmpty || !definitions.isEmpty || !examples.isEmpty
    }

    /// Encodes to JSON compatible with `dictionary_cache.entry_json`.
    public func encode() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self),
              let string = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return string
    }

    /// Decodes from JSON; returns a fallback entry on malformed input.
    public static func decode(_ json: String, fallbackWord: String? = nil) -> DictionaryEntry {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return DictionaryEntry(word: fallbackWord ?? "")
        }
        let word = (obj["word"] as? String) ?? ""
        let pronunciation = obj["pronunciation"] as? String
        let phonetics = (obj["phonetics"] as? [[String: Any]] ?? []).map {
            DictionaryPhonetic(
                label: ($0["label"] as? String) ?? "",
                value: ($0["value"] as? String) ?? ""
            )
        }
        let definitions = (obj["definitions"] as? [[String: Any]] ?? []).map {
            DictionaryDefinition(
                pos: ($0["pos"] as? String) ?? "",
                meanings: ($0["meanings"] as? [Any] ?? []).compactMap { $0 as? String }
            )
        }
        let examples = (obj["examples"] as? [[String: Any]] ?? []).map {
            DictionaryExample(
                text: ($0["text"] as? String) ?? "",
                translation: $0["translation"] as? String
            )
        }
        return DictionaryEntry(
            word: word,
            pronunciation: pronunciation,
            phonetics: phonetics,
            definitions: definitions,
            examples: examples,
            usAudioUrl: obj["usAudioUrl"] as? String,
            ukAudioUrl: obj["ukAudioUrl"] as? String
        )
    }
}
