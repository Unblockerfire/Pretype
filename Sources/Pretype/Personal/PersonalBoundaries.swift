import Foundation

/// Stores positions and physical key classes, so the event tap never extracts
/// keystroke text. The word comes from a permitted Accessibility field.
struct PersonalBoundaries {
    struct Mark: Equatable {
        let position: Int
        let precedingKeys: Int
        let delimiter: Character
    }

    private(set) var position = 0
    private var precedingKeys = 0
    private(set) var marks: [Mark] = []

    mutating func letter() {
        position += 1
        precedingKeys = min(32, precedingKeys + 1)
    }

    mutating func boundary(_ delimiter: Character) {
        position += 1
        if precedingKeys >= 2 {
            marks.append(Mark(position: position, precedingKeys: precedingKeys, delimiter: delimiter))
            if marks.count > 8 { marks.removeFirst() }
        }
        precedingKeys = 0
    }

    mutating func takeMarks() -> [Mark] {
        defer { marks.removeAll(keepingCapacity: true) }
        return marks
    }

    struct Word {
        let range: NSRange
        let text: String
        let before: String
        let after: String
    }

    static func word(at mark: Mark, position: Int, in text: String, caret: Int) -> Word? {
        let ns = text as NSString
        let delimiter = caret - (position - mark.position) - 1
        guard delimiter > 0, delimiter < ns.length,
              ns.substring(with: NSRange(location: delimiter, length: 1)) == String(mark.delimiter) else { return nil }
        let beforeDelimiter = ns.substring(to: delimiter)
        let word = String(beforeDelimiter.reversed().prefix { $0.isLetter || $0 == "'" || $0 == "’" }.reversed())
        guard word.count >= 2, word.utf16.count == mark.precedingKeys else { return nil }
        let start = delimiter - word.utf16.count
        // A current or recently completed domain, identifier, or hyphenated word.
        if delimiter + 1 < ns.length && (mark.delimiter == "." || caret == delimiter + 1) {
            let after = ns.substring(from: delimiter + 1)
            if after.first.map({ $0.isLetter || $0.isNumber || "@_/-".contains($0) }) == true { return nil }
        }
        return Word(range: NSRange(location: start, length: word.utf16.count),
                    text: word, before: String(ns.substring(to: start).suffix(240)),
                    after: String(ns.substring(from: delimiter).prefix(48)))
    }
}
