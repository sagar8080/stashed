import Foundation

/// Validate category restrictions against the labels shown to this conversation.
/// A mention must survive in the right filter even if another occurrence of the
/// same word is part of a merchant name, a longer label or an exclusion phrase.
enum CategoryMentions {
    static let exclusionPattern = #"(?i)\b(?:exclud\w*|without|except|leav(?:e|ing)\s+out|other\s+than|remov(?:e|ing))\b"#

    static func validated(question: String, allowed: Set<String>, measure: String,
                          categories: [String], excludedCategories: [String], resolvedWords: [String] = [],
                          priorCategories: [String] = [], priorExcludedCategories: [String] = []) throws
        -> (categories: [String], excludedCategories: [String]) {
        var names = [String: String]()
        var labels = [String: [[String]]]()
        for name in allowed where name != "none" {
            let key = name.lowercased()
            let parts = tokens(key)
            guard let first = parts.first, names.updateValue(name, forKey: key) == nil else {
                throw CloudMerchantError.response
            }
            labels[first, default: []].append(parts)
        }
        func canonical(_ name: String) throws -> String {
            guard let label = names[name.lowercased()] else { throw CloudMerchantError.response }
            return label
        }
        let included = try categories.map(canonical)
        let excluded = try excludedCategories.map(canonical)
        let selected = Set(included + excluded)
        guard selected.count == included.count + excluded.count else { throw CloudMerchantError.response }

        // Mark the entire phrase before looking for labels. In particular,
        // "other than" is an operator even if the catalog contains "Other".
        let marker = "\u{1}"
        guard !question.contains(marker) else { throw CloudMerchantError.response }
        let marked = question.replacingOccurrences(of: exclusionPattern, with: marker, options: .regularExpression)
        let words = tokens(marked)
        let merchant = merchantSpan(in: words, resolvedWords: resolvedWords)
        var shadowed = Set<String>(), requested = Set<String>(), omitted = Set<String>()
        if question.range(of: #"(?i)\bother\s+than\b"#, options: .regularExpression) != nil, let other = names["other"] {
            shadowed.insert(other)
        }
        var excluding = false, foundExclusion = false, coveredUntil = 0
        for index in words.indices {
            let word = words[index]
            if word == marker {
                guard !excluded.isEmpty else { throw CloudMerchantError.response }
                excluding = true
                foundExclusion = false
                continue
            }
            if excluding && foundExclusion && ["include", "including", "keep", "keeping", "show", "what", "how",
                                               "spend", "spent", "spending", "compare", "only"].contains(word) {
                excluding = false
            }
            guard let options = labels[word] else { continue }
            let matches = options.filter { words[index...].starts(with: $0) }
            guard let longest = matches.max(by: { $0.count < $1.count }) else { continue }
            let end = index + longest.count
            let label = try canonical(longest.joined(separator: " "))
            for shorter in matches where shorter.count < longest.count {
                shadowed.insert(try canonical(shorter.joined(separator: " ")))
            }
            let partOfMerchant = merchant.map { $0.lowerBound <= index && $0.upperBound >= end } ?? false
            if index < coveredUntil || partOfMerchant {
                shadowed.insert(label)
                continue
            }
            coveredUntil = end
            if label.lowercased() == measure && !excluding { continue }
            guard (excluding ? excluded : included).contains(label) else { throw CloudMerchantError.response }
            if excluding {
                omitted.insert(label)
                foundExclusion = true
            } else {
                requested.insert(label)
            }
        }
        // An extra label can silently expand an explicit filter or remove
        // unrelated purchases. Preserve filters carried over from a prior turn.
        func verify(_ actual: [String], required: Set<String>, carried: [String]) throws {
            let extras = Set(actual).subtracting(required).subtracting(try carried.map(canonical))
            guard extras.isDisjoint(with: shadowed), required.isEmpty || extras.isEmpty else {
                throw CloudMerchantError.response
            }
        }
        try verify(included, required: requested, carried: priorCategories)
        try verify(excluded, required: omitted, carried: priorExcludedCategories)
        return (included, excluded)
    }

    private static func tokens(_ text: String) -> [String] {
        text.lowercased().matches(of: /[\p{L}\p{N}_]+|[^\s]/).map { String($0.output) }
    }

    /// A successful lookup alone does not suppress every matching word.
    /// Require the exact contiguous search phrase in a merchant position.
    private static func merchantSpan(in words: [String], resolvedWords: [String]) -> Range<Int>? {
        let phrase = resolvedWords.flatMap(tokens)
        guard !phrase.isEmpty, phrase.allSatisfy({
            $0 != "\u{1}" && !$0.contains(/^c[1-9][0-9]*$/) &&
            !["on", "in", "for", "with", "and", "or", "including", "category", ",", ";"].contains($0)
        }) else { return nil }
        for index in words.indices where ["at", "from", "to"].contains(words[index]) {
            var start = index + 1
            if start < words.count, ["\"", "“"].contains(words[start]) { start += 1 }
            if words[start...].starts(with: phrase) { return start..<(start + phrase.count) }
        }
        return nil
    }
}
