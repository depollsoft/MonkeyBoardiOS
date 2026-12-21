import Foundation

private final class EmojiResources {}

struct EmojiCatalog: Sendable {
    struct Entry: Sendable {
        let name: String
        let category: String
        let glyphs: [String]
        let searchText: String
    }

    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var loaded: EmojiCatalog?

        var current: EmojiCatalog {
            lock.withLock {
                if let loaded { return loaded }
                let catalog = EmojiCatalog()
                loaded = catalog
                return catalog
            }
        }

        func clear() {
            lock.withLock { loaded = nil }
        }
    }

    private static let cache = Cache()
    static var shared: EmojiCatalog { cache.current }
    static func clearCache() { cache.clear() }
    let entries: [Entry]
    private let index: [String: Int]

    private init() {
        let url = Bundle(for: EmojiResources.self).url(forResource: "Emoji", withExtension: "txt")
        let data = url.flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }
            .flatMap { String(data: $0, encoding: .utf8) } ?? ""
        var entries = [Entry]()
        var index = [String: Int]()
        for row in data.split(separator: "\n") where !row.hasPrefix("#") {
            let fields = row.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count == 4 else { continue }
            let glyphs = fields[3].split(separator: " ").compactMap(Self.supportedGlyph)
            guard !glyphs.isEmpty else { continue }
            for glyph in glyphs { index[glyph] = entries.count }
            let name = String(fields[1])
            let searchText = "\(name) \(fields[2])".folding(options: [.diacriticInsensitive, .caseInsensitive],
                                                          locale: Locale(identifier: "en_US"))
            entries.append(Entry(name: name, category: String(fields[0]), glyphs: glyphs, searchText: searchText))
        }
        self.entries = entries
        self.index = index
    }

    private static func supportedGlyph(_ value: Substring) -> String? {
        if value.hasPrefix("17:") {
            guard #available(iOS 26.4, macCatalyst 26.4, *) else { return nil }
            return String(value.dropFirst(3))
        }
        if value.hasPrefix("16:") {
            guard #available(iOS 18.4, macCatalyst 18.4, *) else { return nil }
            return String(value.dropFirst(3))
        }
        return String(value)
    }

    subscript(glyph: String) -> Entry? {
        index[glyph].map { entries[$0] }
    }

    func search(_ query: String) -> [String] {
        let text = query.lowercased().trimmingCharacters(in: .whitespaces)
        let terms = text.split(separator: " ")
        guard !terms.isEmpty else { return [] }
        var exact = [String](), prefixes = [String](), matches = [String]()
        for entry in entries where terms.allSatisfy({ entry.searchText.contains($0) }) {
            let glyph = entry.glyphs[0]
            if entry.name.lowercased() == text { exact.append(glyph) }
            else if entry.searchText.hasPrefix(text) { prefixes.append(glyph) }
            else { matches.append(glyph) }
        }
        return exact + prefixes + matches
    }
}

struct RecentEmoji {
    private let defaults: UserDefaults
    private let key = "recentEmoji"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var glyphs: [String] {
        (defaults.stringArray(forKey: key) ?? []).filter { EmojiCatalog.shared[$0] != nil }
    }

    func record(_ glyph: String) {
        guard EmojiCatalog.shared[glyph] != nil else { return }
        defaults.set([glyph] + glyphs.filter { $0 != glyph }.prefix(29), forKey: key)
    }

    func clear() {
        defaults.removeObject(forKey: key)
    }
}
