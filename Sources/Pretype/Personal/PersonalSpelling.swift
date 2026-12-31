import AppKit

enum CorrectionStrength: String, CaseIterable {
    case conservative = "Conservative"
    case balanced = "Balanced"
    case aggressive = "Aggressive"
}

enum PersonalSpelling {
    // The system dictionary supplies the general candidate list. These are
    // repairs it misses or ranks below an unrelated word.
    private static let common = ["wactualyt": "actually", "coustmor": "customer", "nwe": "new"]
    private static let contractions = [
        "im": "I'm", "ive": "I've",
        "youve": "you've", "youll": "you'll", "youre": "you're",
        "theyre": "they're", "theyve": "they've", "theyll": "they'll",
        "weve": "we've", "dont": "don't", "doesnt": "doesn't", "didnt": "didn't",
        "cant": "can't", "wont": "won't", "isnt": "isn't", "arent": "aren't",
        "wasnt": "wasn't", "werent": "weren't", "havent": "haven't", "hasnt": "hasn't",
        "hadnt": "hadn't", "wouldnt": "wouldn't", "shouldnt": "shouldn't", "couldnt": "couldn't"
    ]
    static let keep: Set<String> = [
        "lol", "lmao", "lmfao", "rofl", "omg", "idk", "imo", "imho", "irl", "brb",
        "tbh", "btw", "fyi", "wip", "afaik", "iirc", "iykyk", "ngl", "ikr", "smh",
        "thx", "ty", "np", "ppl", "pls", "plz", "rn", "fr", "ikr", "gtg", "ttyl",
        "gonna", "wanna", "gotta", "kinda", "sorta", "yall", "nah", "yea", "yep",
        "dev", "repo", "repos", "config", "configs", "auth", "async", "argv", "stdin",
        "stdout", "stderr", "npm", "sudo", "k8s", "json", "yaml", "regex", "localhost",
        "api", "sdk", "cli", "gpu", "cpu", "url", "http", "https", "mlx", "llm",
        "github", "macos", "openai", "omniroute", "swiftui", "postgres", "sqlite"
    ]
    private static let rows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"].map(Array.init)
    private static let positions: [Character: (Double, Int)] = Swift.Dictionary(uniqueKeysWithValues:
        rows.enumerated().flatMap { row, keys in
            keys.enumerated().map { column, key in (key, (Double(column) + Double(row) * 0.25, row)) }
        })

    static func isWord(_ word: String) -> Bool {
        (2...32).contains(word.count) && word.unicodeScalars.allSatisfy {
            (65...90).contains($0.value) || (97...122).contains($0.value) || $0 == "'" || $0 == "’"
        }
    }

    static func eligible(_ word: String, before: String, kept: Set<String>) -> Bool {
        let lower = word.lowercased()
        guard isWord(word), !keep.contains(lower), !kept.contains(lower),
              word.first?.isLetter == true, word.last?.isLetter == true else { return false }
        let line = String(before.suffix(240).reversed().prefix { !$0.isNewline }.reversed())
        let adjoining = String(before.reversed().prefix { !$0.isWhitespace }.reversed())
        return WordCompletion.isProse(token: adjoining + word, line: line)
            && !adjoining.contains(where: { ".-+".contains($0) || $0.isLetter || $0.isNumber })
            && !line.contains("`") && !line.contains("://")
    }

    private static func contraction(_ word: String, lower: String, before: String, after: String) -> String? {
        guard let expanded = contractions[lower], word != word.uppercased() else { return nil }
        let context = before.reversed().drop(while: \.isWhitespace)
        let sentenceStart = (context.first.map { ".!?".contains($0) } ?? true)
            || before.reversed().prefix(while: \.isWhitespace).contains(where: \.isNewline)
        if word != lower {
            guard sentenceStart, word.first?.isUppercase == true, word.dropFirst() == lower.dropFirst() else { return nil }
        }
        let preceding = String(context.prefix(while: \.isLetter).reversed()).lowercased()
        let following = String(after.drop(while: { !$0.isLetter }).prefix(while: \.isLetter)).lowercased()
        if ["im", "cant", "wont"].contains(lower) {
            let nounContext = ["a", "an", "the", "my", "your", "his", "her", "their", "our", "its", "some"]
            if !sentenceStart && nounContext.contains(preceding) { return nil }
            if lower == "im", !sentenceStart, ["to", "via", "by", "over"].contains(preceding) { return nil }
            if lower == "cant", ["angle", "angles", "beam", "beams", "rail", "rails"].contains(following) { return nil }
        }
        if word != lower, let first = expanded.first { return first.uppercased() + expanded.dropFirst() }
        return expanded
    }

    static func distance(_ source: String, _ target: String) -> Double {
        let a = Array(source.lowercased()), b = Array(target.lowercased())
        guard !a.isEmpty, !b.isEmpty else { return Double(max(a.count, b.count)) }
        func close(_ lhs: Character, _ rhs: Character) -> Bool {
            guard let p = positions[lhs], let q = positions[rhs] else { return false }
            return abs(p.0 - q.0) <= 1.1 && abs(p.1 - q.1) <= 1
        }
        var previous = (0...b.count).map(Double.init)
        var twoBack = previous
        for i in 1...a.count {
            var row = [Double(i)] + Array(repeating: 0.0, count: b.count)
            for j in 1...b.count {
                let lhs = a[i-1], rhs = b[j-1]
                let deletion = i > 1 && lhs == a[i-2] ? 0.55 : 0.9
                let insertion = rhs == "'" ? 0.45 : 0.95
                let substitution = lhs == rhs ? 0 : close(lhs, rhs) ? 0.7 : 1.2
                row[j] = min(previous[j] + deletion, row[j-1] + insertion, previous[j-1] + substitution)
                if i > 1, j > 1, lhs == b[j-2], a[i-2] == rhs {
                    row[j] = min(row[j], twoBack[j-2] + 0.55)
                }
            }
            twoBack = previous
            previous = row
        }
        return previous[b.count]
    }

    enum Result: Equatable {
        case unchanged
        case replace(String)
        case uncertain([String])
    }

    // Cache keys include the preceding word because it can resolve a tie.
    // Inference results use a separate in-memory cache in the controller.
    final class Dictionary {
        private var cached: [String: Result] = [:]
        private let checker = NSSpellChecker.shared
        private let language = "en_US"

        func correct(_ word: String, before: String, after: String = "", strength: CorrectionStrength, kept: Set<String>) -> Result {
            guard eligible(word, before: before, kept: kept) else { return .unchanged }
            let lower = word.lowercased()
            if contractions[lower] != nil {
                return contraction(word, lower: lower, before: before, after: after).map(Result.replace) ?? .unchanged
            }
            guard word == lower else { return .unchanged }
            let previous = before.lowercased().split(whereSeparator: { !$0.isLetter }).last.map(String.init) ?? ""
            let key = "\(strength.rawValue) \(previous) \(word)"
            if let result = cached[key] { return result }
            let result = decide(word, previous: previous, strength: strength)
            if cached.count >= 1024 { cached.removeAll(keepingCapacity: true) }
            cached[key] = result
            return result
        }

        private func decide(_ word: String, previous: String, strength: CorrectionStrength) -> Result {
            if let fixed = common[word] {
                return strength == .aggressive || distance(word, fixed) <= 1 ? .replace(fixed) : .unchanged
            }
            let misspelled = checker.checkSpelling(of: word, startingAt: 0, language: language,
                wrap: false, inSpellDocumentWithTag: 0, wordCount: nil)
            guard misspelled.location != NSNotFound else { return .unchanged }

            let range = NSRange(location: 0, length: word.utf16.count)
            let preferred = checker.correction(forWordRange: range, in: word, language: language, inSpellDocumentWithTag: 0)
            let guesses = checker.guesses(forWordRange: range, in: word, language: language, inSpellDocumentWithTag: 0) ?? []
            let limit: Double
            switch strength {
            case .conservative: limit = 0.95
            case .balanced: limit = word.count >= 5 ? 1.45 : 0.95
            case .aggressive: limit = word.count >= 6 ? 2.45 : word.count >= 4 ? 1.45 : 0.95
            }
            // Context votes only among plausible spellings, using common
            // short constructions where the preceding word is informative.
            let expected: Set<String>
            switch previous {
            case "thank", "love", "miss": expected = ["you"]
            case "please", "could", "should", "would": expected = ["check", "change", "send", "schedule"]
            case "our", "your", "the": expected = ["application", "customer", "model", "pricing", "schedule", "users"]
            default: expected = []
            }
            var seen: Set<String> = []
            let ranked = ([preferred].compactMap { $0 } + guesses).prefix(14).enumerated().compactMap {
                (index, candidate) -> (word: String, score: Double)? in
                guard isWord(candidate), candidate == candidate.lowercased(), candidate != word,
                      seen.insert(candidate).inserted else { return nil }
                let cost = distance(word, candidate)
                guard cost <= limit else { return nil }
                let score = cost + Double(index) * 0.09 - (candidate == preferred ? 0.28 : 0)
                    - (expected.contains(candidate) ? 0.4 : 0)
                return (candidate, score)
            }.sorted { $0.score < $1.score }

            guard let best = ranked.first else {
                return strength == .aggressive && word.count >= 5 ? .uncertain([]) : .unchanged
            }
            if strength == .conservative, best.word != preferred { return .unchanged }
            let margin = strength == .aggressive ? 0.18 : 0.35
            if ranked.count == 1 || ranked[1].score - best.score >= margin {
                return .replace(best.word)
            }
            return strength == .aggressive && word.count >= 4 ? .uncertain(ranked.map(\.word)) : .unchanged
        }

        func acceptsInference(_ reply: String, for word: String, candidates: [String]) -> String? {
            let answer = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isWord(answer), answer == answer.lowercased(), answer != word,
                  candidates.isEmpty || candidates.contains(answer),
                  distance(word, answer) <= (word.count >= 7 ? 3.1 : 1.8) else { return nil }
            let misspelled = checker.checkSpelling(of: answer, startingAt: 0, language: language,
                wrap: false, inSpellDocumentWithTag: 0, wordCount: nil)
            return misspelled.location == NSNotFound ? answer : nil
        }
    }
}
