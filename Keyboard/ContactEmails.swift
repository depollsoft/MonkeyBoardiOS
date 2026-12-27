import Contacts
import Foundation
import Observation
import Security

/// Finds addresses for the email layout. Everything stays in memory on this device.
struct EmailSuggester: Sendable {
    struct Contact: Equatable, Sendable {
        let name: String
        let email: String
    }

    struct Suggestion: Equatable {
        /// Shown in the bar. A domain leaves out the part already typed before "@".
        let title: String
        /// Replaces `typed`.
        let address: String
        let accessibilityLabel: String
        let isDomain: Bool
    }

    private struct Entry: Sendable {
        let contact: Contact
        let isOwn: Bool
        let ownOrder: Int
        let usageCount: Int
        let lastUsedAt: Double
        /// Without accents, for matching only: "müller.de" and "muller.de" are different domains.
        let searchEmail: String
        let nameWords: [String]
        let localParts: [String]
    }

    struct UsageMatch: Equatable, Sendable {
        let email: String
        let lower: String
        let prefixHash: Int
    }

    static let commonDomains = ["gmail.com", "icloud.com", "outlook.com", "yahoo.com", "hotmail.com"]
    private static let separators: Set<Character> = [",", ";", "<", "\n"]
    private static let usageBoundaries: Set<Character> = [",", ";", "<", ">", "\n"]
    private static let contextWindowLimit = 100
    private static let allowedLocalSymbols: Set<Character> = Set("!#$%&'*+-/=?^_`{|}~.")
    private let entries: [Entry]
    private let domains: [String]

    init(
        ownEmails: [Contact] = [],
        contacts: [Contact] = [],
        usageCounts: [String: Int] = [:],
        usageRecency: [String: Double] = [:],
        minimumLearnedCount: Int = 2
    ) {
        var normalizedCounts = [String: Int](minimumCapacity: usageCounts.count)
        for (rawEmail, count) in usageCounts where count > 0 {
            let key = rawEmail.lowercased()
            normalizedCounts[key] = max(normalizedCounts[key] ?? 0, count)
        }
        var normalizedRecency = [String: Double](minimumCapacity: usageRecency.count)
        for (rawEmail, timestamp) in usageRecency {
            let key = rawEmail.lowercased()
            normalizedRecency[key] = max(normalizedRecency[key] ?? -.infinity, timestamp)
        }

        // Index contact names so manually added own emails inherit their Contacts name when present.
        var contactNames = [String: String]()
        for contact in contacts where !contact.name.isEmpty {
            let key = contact.email.lowercased()
            if contactNames[key] == nil {
                contactNames[key] = contact.name
            }
        }

        var seen = Set<String>()
        var builtEntries = [Entry]()
        var ownDomains = [String]()
        var seenOwnDomains = Set<String>()

        for (index, own) in ownEmails.enumerated() {
            let trimmedEmail = own.email.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let parts = Self.validEmailParts(trimmedEmail) else { continue }
            let lower = trimmedEmail.lowercased()
            guard seen.insert(lower).inserted else { continue }
            let domain = String(parts.domain)
            if seenOwnDomains.insert(domain).inserted {
                ownDomains.append(domain)
            }
            let name = own.name.isEmpty ? (contactNames[lower] ?? "") : own.name
            let contact = Contact(name: name, email: trimmedEmail)
            builtEntries.append(Entry(
                contact: contact,
                isOwn: true,
                ownOrder: index,
                usageCount: normalizedCounts[lower] ?? 0,
                lastUsedAt: normalizedRecency[lower] ?? 0,
                searchEmail: Self.fold(lower),
                nameWords: Self.words(in: name),
                localParts: Self.words(in: String(parts.local))
            ))
        }

        var domainCounts = [String: Int]()
        for contact in contacts {
            guard let parts = Self.validEmailParts(contact.email) else { continue }
            let lower = contact.email.lowercased()
            guard seen.insert(lower).inserted else { continue }
            domainCounts[String(parts.domain), default: 0] += 1
            builtEntries.append(Entry(
                contact: contact,
                isOwn: false,
                ownOrder: Int.max,
                usageCount: normalizedCounts[lower] ?? 0,
                lastUsedAt: normalizedRecency[lower] ?? 0,
                searchEmail: Self.fold(lower),
                nameWords: Self.words(in: contact.name),
                localParts: Self.words(in: String(parts.local))
            ))
        }

        // Frequently typed addresses that are not in Contacts or My Emails still appear once confirmed by repeat use.
        let threshold = max(1, minimumLearnedCount)
        for (rawEmail, count) in usageCounts where count >= threshold {
            guard let normalized = OwnEmailsStore.normalize(rawEmail),
                  let parts = Self.validEmailParts(normalized) else { continue }
            let lower = normalized.lowercased()
            guard seen.insert(lower).inserted else { continue }
            builtEntries.append(Entry(
                contact: Contact(name: "", email: normalized),
                isOwn: false,
                ownOrder: Int.max,
                usageCount: normalizedCounts[lower] ?? count,
                lastUsedAt: normalizedRecency[lower] ?? 0,
                searchEmail: Self.fold(lower),
                nameWords: [],
                localParts: Self.words(in: String(parts.local))
            ))
        }

        entries = builtEntries
        // Own domains come first, then domains several contacts share (likely work or school), then common ones.
        let shared = domainCounts.filter {
            $0.value > 1 && !seenOwnDomains.contains($0.key) && !Self.commonDomains.contains($0.key)
        }
        .sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map(\.key)
        let common = Self.commonDomains.filter { !seenOwnDomains.contains($0) }
        domains = ownDomains + shared + common
    }

    /// The address or name being typed, after any earlier recipients.
    static func typed(before: String?) -> String {
        let segment = (before ?? "").reversed().prefix { !separators.contains($0) }.reversed()
        return String(segment.drop(while: \.isWhitespace))
    }

    /// Extracts the address surrounding the cursor for usage tracking, along with a stable
    /// recipient-position hash that ignores `<...>` wrappers and rejects clipped context windows.
    static func usageMatch(before: String?, after: String? = nil) -> UsageMatch? {
        let beforeText = before ?? ""
        let afterText = after ?? ""
        if let last = beforeText.last, last.isWhitespace || separators.contains(last) {
            return nil
        }

        // Cursor immediately after a closing angle bracket: `Nora <nora@example.com>|`.
        if beforeText.last == ">" {
            guard afterText.first.map({ $0.isWhitespace || usageBoundaries.contains($0) }) ?? true else {
                return nil
            }
            let withoutClose = beforeText.dropLast()
            guard let openIndex = withoutClose.lastIndex(of: "<") else { return nil }
            let inside = String(withoutClose[withoutClose.index(after: openIndex)...])
            guard !inside.contains(where: \.isWhitespace),
                  let normalized = OwnEmailsStore.normalize(inside) else { return nil }
            let prefix = String(beforeText[..<openIndex])
            return UsageMatch(email: normalized, lower: normalized.lowercased(), prefixHash: prefix.hashValue)
        }

        // Reject an unmatched closing angle bracket right after the cursor unless paired with `<`.
        let leftStart = beforeText.lastIndex(where: { $0.isWhitespace || usageBoundaries.contains($0) })
            .map { beforeText.index(after: $0) } ?? beforeText.startIndex
        let rightEnd = afterText.firstIndex(where: { $0.isWhitespace || usageBoundaries.contains($0) })
            ?? afterText.endIndex

        // If the token touches the outer edge of a full context window, it may be clipped.
        if leftStart == beforeText.startIndex && beforeText.count >= contextWindowLimit { return nil }
        if rightEnd == afterText.endIndex && afterText.count >= contextWindowLimit { return nil }

        let leftPart = beforeText[leftStart...]
        let rightPart = afterText[..<rightEnd]
        let combined = String(leftPart) + String(rightPart)
        guard !combined.isEmpty else { return nil }

        let hasLeadingOpen = leftStart > beforeText.startIndex
            && beforeText[beforeText.index(before: leftStart)] == "<"
        let hasTrailingClose = rightEnd < afterText.endIndex && afterText[rightEnd] == ">"
        if hasTrailingClose && !hasLeadingOpen { return nil }

        guard let normalized = OwnEmailsStore.normalize(combined) else { return nil }
        let prefixEnd = hasLeadingOpen ? beforeText.index(before: leftStart) : leftStart
        let prefix = String(beforeText[..<prefixEnd])
        return UsageMatch(email: normalized, lower: normalized.lowercased(), prefixHash: prefix.hashValue)
    }

    /// Convenience wrapper returning only the extracted email address.
    static func usageCandidate(before: String?, after: String? = nil) -> String? {
        usageMatch(before: before, after: after)?.email
    }

    func suggestions(for typed: String) -> [Suggestion] {
        let query = Self.fold(typed)
        guard !query.isEmpty else { return [] }
        let exact = typed.lowercased()
        // Addresses only match email prefixes. Split a name query once for all contacts.
        let words = entries.isEmpty || query.contains("@") ? [] : Self.words(in: query)
        let people = entries.filter { $0.contact.email.lowercased() != exact }
            .compactMap { entry in rank(entry, query: query, words: words).map { (rank: $0, entry: entry) } }
            .sorted { lhs, rhs in
                if lhs.entry.isOwn != rhs.entry.isOwn { return lhs.entry.isOwn }
                if lhs.entry.isOwn {
                    if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
                    if lhs.entry.ownOrder != rhs.entry.ownOrder { return lhs.entry.ownOrder < rhs.entry.ownOrder }
                } else {
                    // Keep email-prefix and first-name matches in the same primary bucket so frequently
                    // used contacts rise ahead of unused ones without letting last-name matches hijack prefixes.
                    let lhsBucket = lhs.rank <= 1 ? 0 : lhs.rank
                    let rhsBucket = rhs.rank <= 1 ? 0 : rhs.rank
                    if lhsBucket != rhsBucket { return lhsBucket < rhsBucket }
                    if lhs.entry.usageCount != rhs.entry.usageCount { return lhs.entry.usageCount > rhs.entry.usageCount }
                    if lhs.entry.usageCount > 0, lhs.entry.lastUsedAt != rhs.entry.lastUsedAt {
                        return lhs.entry.lastUsedAt > rhs.entry.lastUsedAt
                    }
                    if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
                }
                return (lhs.entry.contact.name, lhs.entry.contact.email) < (rhs.entry.contact.name, rhs.entry.contact.email)
            }
            .map { match in
                let contact = match.entry.contact
                let name = contact.name
                return Suggestion(title: contact.email, address: contact.email,
                                  accessibilityLabel: "Insert \(contact.email)" + (name.isEmpty ? "" : ", \(name)"),
                                  isDomain: false)
            }
        return people.isEmpty ? domainSuggestions(for: typed) : people
    }

    private func rank(_ entry: Entry, query: String, words: [String]) -> Int? {
        if entry.searchEmail.hasPrefix(query) { return 0 }
        guard !words.isEmpty else { return nil }
        // "nora sm" must match a word of the name for each word typed.
        if words.allSatisfy({ word in entry.nameWords.contains { $0.hasPrefix(word) } }) {
            return entry.nameWords.first?.hasPrefix(words[0]) == true ? 1 : 2
        }
        return words.count == 1 && entry.localParts.contains { $0.hasPrefix(query) } ? 3 : nil
    }

    private func domainSuggestions(for typed: String) -> [Suggestion] {
        let parts = typed.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !typed.contains(where: \.isWhitespace) else { return [] }
        let start = parts[1].lowercased()
        guard !domains.contains(start) else { return [] }
        return domains.filter { Self.fold($0).hasPrefix(Self.fold(start)) }.map {
            Suggestion(title: "@" + $0, address: "\(parts[0])@\($0)", accessibilityLabel: "Insert \(parts[0])@\($0)",
                       isDomain: true)
        }
    }

    fileprivate static func validEmailParts(_ email: String) -> (local: Substring, domain: Substring)? {
        let lower = email.lowercased()
        guard lower.count <= 254, !lower.contains(where: \.isWhitespace) else { return nil }
        let parts = lower.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let local = parts[0]
        let domain = parts[1]
        guard !local.isEmpty, local.count <= 64,
              !local.hasPrefix("."), !local.hasSuffix("."), !local.contains(".."),
              local.allSatisfy({ $0.isLetter || $0.isNumber || allowedLocalSymbols.contains($0) }) else {
            return nil
        }
        guard !domain.isEmpty, domain.contains("."),
              !domain.hasPrefix("."), !domain.hasSuffix("."), !domain.contains("..") else {
            return nil
        }
        let labels = domain.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2,
              labels.allSatisfy({ label in
                  !label.isEmpty && label.count <= 63 &&
                  !label.hasPrefix("-") && !label.hasSuffix("-") &&
                  label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
              }) else {
            return nil
        }
        return (local, domain)
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    private static func words(in text: String) -> [String] {
        fold(text).split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}

/// Backing store for syncing the user's own emails between the companion app and keyboard extension.
protocol OwnEmailsSharedStore: AnyObject {
    func read() -> OwnEmailsStore.StoredState?
    func write(_ state: OwnEmailsStore.StoredState)
}

/// Stores the user's own email addresses locally and syncs them to the installed keyboard via Keychain.
@MainActor
@Observable
final class OwnEmailsStore {
    struct Entry: Codable, Equatable, Sendable {
        let email: String
        let name: String

        init(email: String, name: String = "") {
            self.email = email
            self.name = name
        }

        var contact: EmailSuggester.Contact {
            EmailSuggester.Contact(name: name, email: email)
        }
    }

    struct StoredState: Codable, Equatable, Sendable {
        var entries: [Entry]
        var updatedAt: Double

        static let empty = StoredState(entries: [], updatedAt: 0)
    }

    static let shared = OwnEmailsStore(defaults: .standard, sharedStore: KeychainOwnEmailsStore())

    private static let stateKey = "ownEmailEntriesState"
    private static let updatedAtKey = "ownEmailsUpdatedAt"
    private static let limit = 50

    private let defaults: UserDefaults?
    private let sharedStore: (any OwnEmailsSharedStore)?
    private var state: StoredState

    private(set) var entries: [Entry] = []
    private(set) var version: Int = 0

    var contacts: [EmailSuggester.Contact] {
        entries.map(\.contact)
    }

    /// Standalone in-memory store for isolated tests.
    init(initialEntries: [Entry] = []) {
        self.defaults = nil
        self.sharedStore = nil
        let sanitized = Self.sanitized(initialEntries)
        self.state = StoredState(entries: sanitized, updatedAt: 0)
        self.entries = sanitized
    }

    init(defaults: UserDefaults, sharedStore: (any OwnEmailsSharedStore)? = nil) {
        self.defaults = defaults
        self.sharedStore = sharedStore
        let local = Self.readLocalState(from: defaults)
        self.state = local
        self.entries = local.entries
        reload()
    }

    /// Validates and trims an email address for storage or usage tracking.
    nonisolated static func normalize(_ raw: String) -> String? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("<"), trimmed.hasSuffix(">"), trimmed.count > 2 {
            trimmed = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let parts = EmailSuggester.validEmailParts(trimmed),
              let tld = parts.domain.split(separator: ".").last,
              (tld.count >= 2 && tld.allSatisfy(\.isLetter)) || (tld.hasPrefix("xn--") && tld.count >= 6) else {
            return nil
        }
        return trimmed
    }

    func contains(_ rawEmail: String) -> Bool {
        guard let normalized = Self.normalize(rawEmail)?.lowercased() else { return false }
        return entries.contains { $0.email.lowercased() == normalized }
    }

    @discardableResult
    func add(email rawEmail: String, name rawName: String = "") -> Bool {
        guard let normalized = Self.normalize(rawEmail) else { return false }
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = normalized.lowercased()
        var updated = state.entries
        if let index = updated.firstIndex(where: { $0.email.lowercased() == lower }) {
            guard !name.isEmpty, updated[index].name.isEmpty else { return false }
            updated[index] = Entry(email: updated[index].email, name: name)
            persist(updated)
            return true
        }
        guard updated.count < Self.limit else { return false }
        updated.append(Entry(email: normalized, name: name))
        persist(updated)
        return true
    }

    @discardableResult
    func importContact(name rawName: String, emails: [String]) -> Int {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        var updated = state.entries
        var changed = 0
        for raw in emails {
            guard let normalized = Self.normalize(raw) else { continue }
            let lower = normalized.lowercased()
            if let index = updated.firstIndex(where: { $0.email.lowercased() == lower }) {
                if !name.isEmpty, updated[index].name.isEmpty {
                    updated[index] = Entry(email: updated[index].email, name: name)
                    changed += 1
                }
            } else if updated.count < Self.limit {
                updated.append(Entry(email: normalized, name: name))
                changed += 1
            }
        }
        if changed > 0 {
            persist(updated)
        }
        return changed
    }

    @discardableResult
    func update(oldEmail: String, to newRaw: String, name: String? = nil) -> Bool {
        guard let normalized = Self.normalize(newRaw) else { return false }
        let oldLower = oldEmail.lowercased()
        let newLower = normalized.lowercased()
        var updated = state.entries
        guard let index = updated.firstIndex(where: { $0.email.lowercased() == oldLower }) else { return false }
        if oldLower != newLower, updated.contains(where: { $0.email.lowercased() == newLower }) {
            return false
        }
        let resolvedName = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? updated[index].name
        updated[index] = Entry(email: normalized, name: resolvedName)
        persist(updated)
        return true
    }

    func remove(emails: [String]) {
        let keys = Set(emails.map { $0.lowercased() })
        guard !keys.isEmpty else { return }
        let updated = state.entries.filter { !keys.contains($0.email.lowercased()) }
        guard updated.count != state.entries.count else { return }
        persist(updated)
    }

    func remove(atOffsets offsets: IndexSet) {
        var updated = state.entries
        for index in offsets.sorted(by: >) where updated.indices.contains(index) {
            updated.remove(at: index)
        }
        guard updated.count != state.entries.count else { return }
        persist(updated)
    }

    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        var updated = state.entries
        let moving = source.sorted().compactMap { updated.indices.contains($0) ? updated[$0] : nil }
        guard !moving.isEmpty else { return }
        var adjustedDestination = destination
        for index in source.sorted(by: >) where updated.indices.contains(index) {
            if index < adjustedDestination { adjustedDestination -= 1 }
            updated.remove(at: index)
        }
        let clamped = max(0, min(adjustedDestination, updated.count))
        updated.insert(contentsOf: moving, at: clamped)
        guard updated != state.entries else { return }
        persist(updated)
    }

    func removeAll() {
        guard !state.entries.isEmpty || state.updatedAt > 0 else { return }
        persist([])
    }

    func reload() {
        guard let defaults else { return }
        let local = Self.readLocalState(from: defaults)
        var resolved = local
        if let shared = sharedStore?.read() {
            let sanitizedShared = StoredState(entries: Self.sanitized(shared.entries), updatedAt: shared.updatedAt)
            if sanitizedShared.updatedAt > local.updatedAt {
                resolved = sanitizedShared
                writeLocal(resolved)
            } else if local.updatedAt > sanitizedShared.updatedAt {
                sharedStore?.write(local)
            }
        } else if local.updatedAt > 0 {
            sharedStore?.write(local)
        }
        apply(resolved)
    }

    private func persist(_ newEntries: [Entry]) {
        let now = max(Date().timeIntervalSince1970, state.updatedAt + 0.001)
        let newState = StoredState(entries: Self.sanitized(newEntries), updatedAt: now)
        writeLocal(newState)
        sharedStore?.write(newState)
        apply(newState)
    }

    private func writeLocal(_ newState: StoredState) {
        guard let defaults else { return }
        if let data = try? JSONEncoder().encode(newState) {
            defaults.set(data, forKey: Self.stateKey)
        }
        defaults.set(newState.updatedAt, forKey: Self.updatedAtKey)
    }

    private func apply(_ newState: StoredState) {
        let changed = newState.entries != entries
        state = newState
        entries = newState.entries
        if changed {
            version &+= 1
        }
    }

    private static func readLocalState(from defaults: UserDefaults) -> StoredState {
        if let data = defaults.data(forKey: stateKey),
           let decoded = try? JSONDecoder().decode(StoredState.self, from: data) {
            return StoredState(entries: sanitized(decoded.entries), updatedAt: decoded.updatedAt)
        }
        return .empty
    }

    private static func sanitized(_ rawEntries: [Entry]) -> [Entry] {
        var seen = Set<String>()
        var result = [Entry]()
        for entry in rawEntries {
            guard let normalized = normalize(entry.email) else { continue }
            let lower = normalized.lowercased()
            guard seen.insert(lower).inserted else { continue }
            let name = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
            result.append(Entry(email: normalized, name: name))
            if result.count >= limit { break }
        }
        return result
    }
}

private final class KeychainOwnEmailsStore: OwnEmailsSharedStore {
    private static let service = "xyz.depollsoft.monkeykeyboard.ownEmails"
    private static let account = "ownEmails"

    func read() -> OwnEmailsStore.StoredState? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(OwnEmailsStore.StoredState.self, from: data)
    }

    func write(_ state: OwnEmailsStore.StoredState) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account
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

/// Tracks frequently used email addresses on device so repeated addresses rank ahead of other contacts.
@MainActor
final class EmailUsageHistory {
    static let shared = EmailUsageHistory(url: URL.cachesDirectory.appending(path: "EmailUsage.plist"))
    private static let writer = DispatchQueue(label: "EmailUsageHistory", qos: .utility)

    private struct Record: Codable, Sendable {
        var email: String
        var count: Int
        var lastUsedAt: Double
    }

    private struct State: Codable, Sendable {
        var records = [String: Record]()

        mutating func record(_ email: String, at timestamp: Double) {
            let key = email.lowercased()
            if var existing = records[key] {
                existing.count = min(255, existing.count + 1)
                existing.lastUsedAt = max(existing.lastUsedAt, timestamp)
                records[key] = existing
                return
            }
            if records.count >= 128 {
                let victims = records.sorted {
                    if $0.value.count != $1.value.count { return $0.value.count < $1.value.count }
                    return $0.value.lastUsedAt < $1.value.lastUsedAt
                }.prefix(32)
                for entry in victims {
                    records.removeValue(forKey: entry.key)
                }
                for key in Array(records.keys) {
                    if var record = records[key] {
                        record.count = max(1, record.count / 2)
                        records[key] = record
                    }
                }
            }
            records[key] = Record(email: email, count: 1, lastUsedAt: timestamp)
        }

        func write(to url: URL) throws {
            try PropertyListEncoder().encode(self).write(to: url, options: .protectedCache)
        }
    }

    private let url: URL?
    private var state = State()
    private var pendingSave: Task<Void, Never>?

    var counts: [String: Int] {
        var result = [String: Int](minimumCapacity: state.records.count)
        for record in state.records.values {
            result[record.email] = record.count
        }
        return result
    }

    var recency: [String: Double] {
        var result = [String: Double](minimumCapacity: state.records.count)
        for record in state.records.values {
            result[record.email] = record.lastUsedAt
        }
        return result
    }

    /// Standalone in-memory history for tests.
    init() {
        self.url = nil
    }

    init(url: URL) {
        self.url = url
        let saved = Self.writer.sync { () -> State? in
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? PropertyListDecoder().decode(State.self, from: data)
        }
        state = saved ?? State()
    }

    func record(_ rawEmail: String, at timestamp: TimeInterval = Date().timeIntervalSince1970) {
        guard let normalized = OwnEmailsStore.normalize(rawEmail) else { return }
        state.record(normalized, at: timestamp)
        if url != nil, pendingSave == nil {
            pendingSave = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { self?.flush() }
            }
        }
    }

    func clear() {
        pendingSave?.cancel()
        pendingSave = nil
        state = State()
        if let url {
            Self.writer.sync {
                if FileManager.default.fileExists(atPath: url.path) {
                    try? FileManager.default.removeItem(at: url)
                }
            }
        }
    }

    func flush() {
        guard let url, pendingSave != nil else { return }
        pendingSave?.cancel()
        pendingSave = nil
        let snapshot = state
        Self.writer.async {
            try? snapshot.write(to: url)
        }
    }
}

/// Reads addresses from Contacts after the companion app gets permission. The keyboard never
/// asks: iOS cannot show the prompt over every host app, and typing must not be interrupted.
enum ContactEmails {
    /// Keeps the keyboard extension well inside its memory limit.
    private static let limit = 5000

    static var status: CNAuthorizationStatus { CNContactStore.authorizationStatus(for: .contacts) }

    static var isAllowed: Bool {
        if #available(iOS 18.0, macCatalyst 18.0, *), status == .limited { return true }
        return status == .authorized
    }

    static func requestAccess() async {
        _ = try? await CNContactStore().requestAccess(for: .contacts)
    }

    static func displayName(for contact: CNContact) -> String {
        let personal = [contact.givenName, contact.familyName, contact.nickname].filter { !$0.isEmpty }
        return personal.isEmpty ? contact.organizationName : personal.joined(separator: " ")
    }

    @concurrent
    static func load() async -> [EmailSuggester.Contact] {
        guard isAllowed else { return [] }
        let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey,
                    CNContactOrganizationNameKey, CNContactEmailAddressesKey]
        let request = CNContactFetchRequest(keysToFetch: keys.map { $0 as CNKeyDescriptor })
        var found = [EmailSuggester.Contact]()
        try? CNContactStore().enumerateContacts(with: request) { contact, stop in
            guard !contact.emailAddresses.isEmpty else { return }
            let name = displayName(for: contact)
            found += contact.emailAddresses.map { EmailSuggester.Contact(name: name, email: $0.value as String) }
            if found.count >= limit || Task.isCancelled { stop.pointee = true }
        }
        return found
    }
}
