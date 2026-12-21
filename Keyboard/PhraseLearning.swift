import CryptoKit
import Foundation

/// The practice keyboard and extension each have their own switch and cache.
/// Keep the switch in local preferences so a cache purge preserves opt-outs.
@MainActor
final class PhraseLearning {
    static let shared = PhraseLearning(url: URL.cachesDirectory.appending(path: "PhraseLearning.plist"), defaults: .standard)
    private static let writer = DispatchQueue(label: "PhraseLearning", qos: .utility)
    private static let enabledKey = "learnPhrases"
    private let storage: (url: URL, defaults: UserDefaults)?
    private var pendingSave: Task<Void, Never>?
    private var state = State()
    private(set) var enabled: Bool

    private struct State: Codable, Sendable {
        // One use is not enough to keep the words or suggest them.
        var seenOnce = [Data]()
        var counts = [String: Int]()

        private mutating func makeRoom() {
            guard counts.count >= 512 else { return }
            // Retire the weakest phrases in batches and age the survivors
            // so new habits can overtake old ones.
            for entry in counts.sorted(by: { $0.value < $1.value }).prefix(64) {
                counts.removeValue(forKey: entry.key)
            }
            counts = counts.mapValues { max(2, $0 / 2) }
        }

        mutating func update(_ phrase: String, by delta: Int) {
            if let count = counts[phrase], count + delta >= 2 {
                counts[phrase] = min(255, count + delta)
                return
            }
            let fingerprint = Data(SHA256.hash(data: Data(phrase.utf8)).prefix(16))
            if counts.removeValue(forKey: phrase) != nil {
                seenOnce.append(fingerprint)
            } else if let index = seenOnce.firstIndex(of: fingerprint) {
                seenOnce.remove(at: index)
                if delta > 0 {
                    makeRoom()
                    counts[phrase] = 2
                }
            } else if delta > 0 {
                seenOnce.append(fingerprint)
            }
            if seenOnce.count > 2048 { seenOnce.removeFirst(256) }
        }

        func write(to url: URL) throws {
            try PropertyListEncoder().encode(self).write(to: url, options: [.atomic, .completeFileProtection])
        }
    }

    /// Standalone keyboards can learn without sharing or persisting their input.
    init() {
        storage = nil
        enabled = true
    }

    init(url: URL, defaults: UserDefaults) {
        storage = (url, defaults)
        enabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        guard enabled else { return }
        let saved = Self.writer.sync { () -> State? in
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? PropertyListDecoder().decode(State.self, from: data)
        }
        state = saved ?? State()
    }

    func setEnabled(_ value: Bool) throws {
        guard enabled != value else { return }
        // Serialize deletion with any in-flight write. A delayed save must
        // never recreate the file after the person turns learning off.
        if let (url, defaults) = storage {
            try Self.writer.sync {
                if FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.removeItem(at: url)
                }
            }
            defaults.set(value, forKey: Self.enabledKey)
        }
        pendingSave?.cancel()
        pendingSave = nil
        state = State()
        enabled = value
    }

    func flush() {
        guard let url = storage?.url, pendingSave != nil else { return }
        pendingSave?.cancel()
        pendingSave = nil
        Self.writer.async { [state, url] in try? state.write(to: url) }
    }

    /// Only the verified suffix typed by this keyboard enters this method.
    /// Compare completed tokens on either side of the edit so undoing a
    /// correction or deleting and retyping a space doesn't boost a phrase.
    @discardableResult
    func edit(_ typed: String, deleting: Int, inserting text: String) -> String {
        let retained = String(typed.dropLast(deleting))
        let updated = retained + text
        // A period might become part of a domain on the next tap. Recheck
        // the boundary on either side of the edit, including on backspace.
        let extendsPunctuation = retained.last.map { ".,!?;:…".contains($0) } == true
        let offset = retained.count - (extendsPunctuation ? 1 : 0)
        let removed = Self.phrases(in: typed, after: offset)
        let added = Self.phrases(in: updated, after: offset)
        if enabled, removed != added {
            for phrase in removed { state.update(phrase, by: -1) }
            for phrase in added { state.update(phrase, by: 1) }
            if storage != nil, pendingSave == nil {
                pendingSave = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(2))
                    if !Task.isCancelled { self?.flush() }
                }
            }
        }
        return updated
    }

    private static func phrases(in text: String, after offset: Int) -> [String] {
        let delimiters = " .,!?;:…\n"
        guard offset < text.count, text.dropFirst(offset).contains(where: delimiters.contains) else { return [] }
        var result = [String]()
        var words = [String]()
        var token = ""
        let characters = Array(text)
        for (index, ch) in characters.enumerated() {
            let boundary = ch.isWhitespace || (delimiters.contains(ch) &&
                (index + 1 == characters.count || delimiters.contains(characters[index + 1])))
            guard boundary else {
                token.append(ch == "’" ? "'" : ch)
                continue
            }
            let word = token.lowercased()
            token = ""
            if (1...24).contains(word.count), word.first?.isLetter == true, word.last?.isLetter == true,
               word.allSatisfy({ $0.isASCII && ($0.isLetter || $0 == "'") }),
               !SwipeLexicon.isExcludedCompletion(word) {
                words.append(word)
                if index >= offset {
                    for length in [2, 3] where words.count >= length {
                        result.append(words.suffix(length).joined(separator: " "))
                    }
                }
            } else {
                words.removeAll()
            }
            if ch != " " { words.removeAll() }
        }
        return result
    }

    func suggestions(for context: WordContext) -> [String] {
        guard enabled, context.atEnd, context.timeSuggestions.isEmpty else { return [] }
        let prefix = context.prefix.lowercased().replacingOccurrences(of: "’", with: "'")
        let history = context.history
        let pair = history.count >= 2 ? history.suffix(2).joined(separator: " ") + " " : nil
        let last = history.last.map { $0 + " " }
        var matches = [(value: String, depth: Int, count: Int)]()
        for (phrase, count) in state.counts {
            let value: String
            let depth: Int
            if let pair, phrase.hasPrefix(pair) {
                value = String(phrase.dropFirst(pair.count))
                depth = 2
            } else if let last, phrase.hasPrefix(last) {
                value = String(phrase.dropFirst(last.count))
                depth = 1
            } else if history.isEmpty, prefix.count >= 2, phrase.hasPrefix(prefix),
                      phrase.split(separator: " ").count == 2 {
                value = phrase
                depth = 0
            } else {
                continue
            }
            guard value.hasPrefix(prefix), value != prefix else { continue }
            matches.append((value, depth, count))
        }
        matches.sort {
            if $0.depth != $1.depth { return $0.depth > $1.depth }
            if $0.count != $1.count { return $0.count > $1.count }
            return $0.value < $1.value
        }
        var result = [String]()
        for match in matches where !result.contains(match.value) {
            result.append(match.value)
            if result.count == 2 { break }
        }
        return result
    }
}
