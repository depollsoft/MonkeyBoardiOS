import Foundation

extension Data.WritingOptions {
    /// For caches of what the person typed or copied: unreadable while the device is locked.
    /// Only unit tests run in Mac Catalyst, where macOS refuses to create such files while the
    /// screen is locked, so tests there use the default protection.
    static var protectedCache: Data.WritingOptions {
        #if targetEnvironment(macCatalyst)
        .atomic
        #else
        [.atomic, .completeFileProtection]
        #endif
    }
}

/// A local, non-backed-up file exists only while history is on. Deleting it
/// erases all clips. A system cache purge also returns history to off.
struct ClipboardHistory {
    static let limit = 20
    static let byteLimit = 4096
    private let url: URL

    private struct State: Codable {
        var items = [String]()
        // Keep the change count even after Clear, so reopening the keyboard
        // doesn't bring back the clip the user just removed.
        var changeCount: Int?

        mutating func add(_ text: String) {
            guard text.utf8.count <= ClipboardHistory.byteLimit,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            items.removeAll { $0 == text }
            items.insert(text, at: 0)
            if items.count > ClipboardHistory.limit { items.removeLast() }
        }
    }

    init(url: URL = URL.cachesDirectory.appending(path: "ClipboardHistory.json")) {
        self.url = url
    }

    var enabled: Bool { FileManager.default.fileExists(atPath: url.path) }

    func clips() throws -> [String] {
        try read()?.items ?? []
    }

    func setEnabled(_ enabled: Bool) throws {
        guard enabled != self.enabled else { return }
        if enabled {
            try write(State())
        } else {
            try FileManager.default.removeItem(at: url)
        }
    }

    @discardableResult
    func capture(changeCount: Int, readText: () -> String?) throws -> Bool {
        guard var state = try read(), state.changeCount != changeCount else { return false }
        state.changeCount = changeCount
        if let text = readText() { state.add(text) }
        try write(state)
        return true
    }

    func remove(_ text: String) throws {
        guard var state = try read() else { return }
        state.items.removeAll { $0 == text }
        try write(state)
    }

    func clear() throws {
        guard var state = try read() else { return }
        state.items.removeAll()
        try write(state)
    }

    private func read() throws -> State? {
        guard enabled else { return nil }
        return try JSONDecoder().decode(State.self, from: Data(contentsOf: url))
    }

    private func write(_ state: State) throws {
        try JSONEncoder().encode(state).write(to: url, options: .protectedCache)
    }
}
