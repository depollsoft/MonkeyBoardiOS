import Foundation
import Observation
import Security

/// Stores user-confirmed words locally and syncs them between the companion app
/// and keyboard extension via the shared keychain access group.
@MainActor
@Observable
final class UserDictionary {
    static let shared = UserDictionary()

    private static let wordsKey = "userDictionaryWords"
    private static let updatedAtKey = "userDictionaryUpdatedAt"
    private static let resetArgumentKey = "resetUserDictionary"

    private let defaults: UserDefaults
    private let syncShared: Bool

    private(set) var words: [String] = []
    private(set) var version: Int = 0
    @ObservationIgnored private var lowerToWord = [String: String]()
    @ObservationIgnored private(set) var swipeBuckets = [Int: [SwipeLexicon.Entry]]()

    init(defaults: UserDefaults = .standard, syncShared: Bool = true) {
        self.defaults = defaults
        self.syncShared = syncShared
        if Self.shouldResetFromArguments(defaults) {
            defaults.removeObject(forKey: Self.wordsKey)
            defaults.removeObject(forKey: Self.updatedAtKey)
            if syncShared {
                SharedUserDictionaryStore.write([], updatedAt: Date().timeIntervalSince1970)
            }
            apply([])
        } else {
            reload()
        }
    }

    static func normalize(_ raw: String) -> String? {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "’", with: "'")
        guard (2...35).contains(trimmed.count),
              trimmed.contains(where: \.isLetter),
              trimmed.allSatisfy({ $0.isLetter || ($0.isASCII && $0.isNumber) || $0 == "'" || $0 == "-" }) else {
            return nil
        }
        return trimmed
    }

    func contains(_ word: String) -> Bool {
        let key = word.replacingOccurrences(of: "’", with: "'").lowercased()
        return lowerToWord[key] != nil
    }

    func canonicalWord(for word: String) -> String? {
        let key = word.replacingOccurrences(of: "’", with: "'").lowercased()
        return lowerToWord[key]
    }

    @discardableResult
    func add(_ raw: String) -> Bool {
        guard let normalized = Self.normalize(raw) else { return false }
        let key = normalized.lowercased()
        if lowerToWord[key] == normalized { return false }
        var map = lowerToWord
        map[key] = normalized
        commit(Array(map.values))
        return true
    }

    @discardableResult
    func update(oldWord: String, to newRaw: String) -> Bool {
        guard let normalized = Self.normalize(newRaw) else { return false }
        let oldKey = oldWord.replacingOccurrences(of: "’", with: "'").lowercased()
        let newKey = normalized.lowercased()
        guard lowerToWord[oldKey] != nil else { return add(normalized) }
        if oldKey == newKey && lowerToWord[oldKey] == normalized { return false }
        var map = lowerToWord
        map.removeValue(forKey: oldKey)
        map[newKey] = normalized
        commit(Array(map.values))
        return true
    }

    @discardableResult
    func remove(_ word: String) -> Bool {
        let key = word.replacingOccurrences(of: "’", with: "'").lowercased()
        guard lowerToWord[key] != nil else { return false }
        var map = lowerToWord
        map.removeValue(forKey: key)
        commit(Array(map.values))
        return true
    }

    func removeAll() {
        guard !words.isEmpty else { return }
        commit([])
    }

    func completions(forPrefix prefix: String, limit: Int = 3) -> [String] {
        guard limit > 0 else { return [] }
        let clean = prefix.replacingOccurrences(of: "’", with: "'").lowercased()
        guard !clean.isEmpty else { return [] }
        var matches = [String]()
        for word in words {
            let lower = word.lowercased()
            if lower.hasPrefix(clean) && lower != clean {
                matches.append(word)
            }
        }
        matches.sort { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count < rhs.count }
            return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
        }
        if matches.count > limit {
            return Array(matches.prefix(limit))
        }
        return matches
    }

    func reload() {
        let localWords = Self.sanitized(defaults.stringArray(forKey: Self.wordsKey) ?? [])
        let localUpdated = defaults.double(forKey: Self.updatedAtKey)
        var resolved = localWords

        if syncShared {
            if let shared = SharedUserDictionaryStore.read() {
                if shared.updatedAt > localUpdated {
                    resolved = Self.sanitized(shared.words)
                    defaults.set(resolved, forKey: Self.wordsKey)
                    defaults.set(shared.updatedAt, forKey: Self.updatedAtKey)
                } else if localUpdated > shared.updatedAt {
                    SharedUserDictionaryStore.write(localWords, updatedAt: localUpdated)
                }
            } else if localUpdated > 0 {
                SharedUserDictionaryStore.write(localWords, updatedAt: localUpdated)
            }
        }

        if resolved != words {
            apply(resolved)
        }
    }

    private func commit(_ rawWords: [String]) {
        let sorted = Self.sanitized(rawWords)
        let now = Date().timeIntervalSince1970
        defaults.set(sorted, forKey: Self.wordsKey)
        defaults.set(now, forKey: Self.updatedAtKey)
        if syncShared {
            SharedUserDictionaryStore.write(sorted, updatedAt: now)
        }
        apply(sorted)
    }

    private func apply(_ sorted: [String]) {
        words = sorted
        var map = [String: String](minimumCapacity: sorted.count)
        var buckets = [Int: [SwipeLexicon.Entry]]()
        for word in sorted {
            map[word.lowercased()] = word
            if let item = Self.swipeEntry(for: word) {
                buckets[item.bucket, default: []].append(item.entry)
            }
        }
        lowerToWord = map
        swipeBuckets = buckets
        version &+= 1
    }

    private static func sanitized(_ rawWords: [String]) -> [String] {
        var map = [String: String]()
        for raw in rawWords {
            guard let normalized = normalize(raw) else { continue }
            map[normalized.lowercased()] = normalized
        }
        return map.values.sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
    }

    private static func swipeEntry(for word: String) -> (bucket: Int, entry: SwipeLexicon.Entry)? {
        var keys = [UInt8]()
        for byte in word.utf8 {
            let lower = byte | 32
            guard (97...122).contains(lower), keys.last != lower - 97 else { continue }
            keys.append(lower - 97)
        }
        guard keys.count >= 2, let start = keys.first, let end = keys.last else { return nil }
        return (Int(start) * 26 + Int(end), SwipeLexicon.Entry(word: word, keys: keys, prior: 0.25))
    }

    private static func shouldResetFromArguments(_ defaults: UserDefaults) -> Bool {
        let args = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        guard let raw = args[resetArgumentKey] else { return false }
        if let value = raw as? Bool { return value }
        if let value = raw as? NSNumber { return value.boolValue }
        if let value = raw as? String { return (value as NSString).boolValue }
        return false
    }
}

/// Syncs the user dictionary between the app and keyboard extension using the shared keychain access group.
private enum SharedUserDictionaryStore {
    struct Record: Codable {
        let words: [String]
        let updatedAt: Double
    }

    private static let service = "xyz.depollsoft.monkeykeyboard.dictionary"
    private static let account = "userWords"

    static func read() -> Record? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(Record.self, from: data)
    }

    static func write(_ words: [String], updatedAt: Double) {
        guard let data = try? JSONEncoder().encode(Record(words: words, updatedAt: updatedAt)) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = query
            addQuery.merge(attributes) { _, new in new }
            SecItemAdd(addQuery as CFDictionary, nil)
        }
    }
}
