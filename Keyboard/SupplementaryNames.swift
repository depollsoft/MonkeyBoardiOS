import Foundation

/// The extension gets unpaired words from iOS, mixed with shortcuts and
/// common words. Keep only single names whose input matches their spelling.
/// This index lives in memory and is independent of the saved dictionary.
struct SupplementaryNames: Sendable {
    private var spelling = [String: String]()
    private var keys = [String]()
    var isEmpty: Bool { keys.isEmpty }

    init(_ entries: [(input: String, text: String)] = []) {
        for (input, text) in entries {
            guard text.first?.isUppercase == true, text.last?.isLetter == true,
                  text.contains(where: \.isLowercase), (3...28).contains(text.count),
                  text.allSatisfy({ $0.isLetter || $0 == "'" || $0 == "’" || $0 == "-" }) else { continue }
            let key = Self.key(text)
            guard Self.key(input) == key, !SwipeLexicon.isExcludedCompletion(key),
                  SwipeLexicon.canonicalCompletions[key] == nil else { continue }
            spelling[key] = text
        }
        keys = spelling.keys.sorted()
    }

    private static func key(_ word: String) -> String {
        let lower = word.lowercased()
        return lower.contains("’") ? lower.replacingOccurrences(of: "’", with: "'") : lower
    }

    func exact(_ lower: String) -> String? {
        guard !keys.isEmpty else { return nil }
        let key = Self.key(lower)
        if let name = spelling[key] { return name }
        if key.hasSuffix("'s"), let name = spelling[String(key.dropLast(2))] {
            return name + lower.suffix(2)
        }
        return nil
    }

    /// Look at a bounded slice even with thousands of contacts.
    func matches(_ prefix: String) -> [(key: String, name: String)] {
        guard !keys.isEmpty, prefix.count >= 2 else { return [] }
        let prefix = Self.key(prefix)
        var start = 0, end = keys.count
        while start < end {
            let mid = (start + end) / 2
            if keys[mid] < prefix { start = mid + 1 } else { end = mid }
        }
        return keys[start...].prefix(16).prefix { $0.hasPrefix(prefix) }.map { ($0, spelling[$0]!) }
    }
}
