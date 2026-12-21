import Foundation

/// Metadata for a theme entry in the upstream `mbadolato/iTerm2-Color-Schemes` pack.
struct ItermColorSchemeMetadata: Equatable, Hashable, Identifiable, Sendable {
    let id: String
    let name: String
    let path: String

    /// Builds a stable MonkeyBoard/MonkeySSH-compatible theme ID from a scheme name.
    static func buildThemeID(for schemeName: String) -> String {
        let normalized = schemeName
            .replacingOccurrences(of: "+", with: " plus ")
            .lowercased()
        var slug = ""
        var lastWasDash = true
        for scalar in normalized.unicodeScalars {
            let isWord = (scalar.value >= 97 && scalar.value <= 122)
                || (scalar.value >= 48 && scalar.value <= 57)
            if isWord {
                slug.unicodeScalars.append(scalar)
                lastWasDash = false
            } else if !lastWasDash {
                slug.append("-")
                lastWasDash = true
            }
        }
        while slug.hasSuffix("-") {
            slug.removeLast()
        }
        return slug.isEmpty ? "iterm2-theme" : "iterm2-\(slug)"
    }

    static func fromPath(_ path: String) -> ItermColorSchemeMetadata {
        let filename = path.split(separator: "/").last.map(String.init) ?? path
        let name: String
        if filename.hasSuffix(".itermcolors") {
            name = String(filename.dropLast(".itermcolors".count))
        } else {
            name = filename
        }
        return ItermColorSchemeMetadata(
            id: buildThemeID(for: name),
            name: name,
            path: path
        )
    }

    /// Raw GitHub URL for downloading this `.itermcolors` XML plist.
    var rawURL: URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "raw.githubusercontent.com"
        let encodedSegments = path.split(separator: "/").map { segment in
            String(segment).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String(segment)
        }
        components.percentEncodedPath = "/mbadolato/iTerm2-Color-Schemes/master/" + encodedSegments.joined(separator: "/")
        return components.url!
    }
}

enum ItermColorSchemeError: LocalizedError, Equatable, Sendable {
    case network(String)
    case httpStatus(Int, String)
    case invalidCatalog(String)
    case invalidPlist(String)

    var errorDescription: String? {
        switch self {
        case let .network(message):
            return message
        case let .httpStatus(code, context):
            return "GitHub returned HTTP \(code) while loading \(context)."
        case let .invalidCatalog(message):
            return message
        case let .invalidPlist(message):
            return message
        }
    }
}

/// Parses an iTerm2 `.itermcolors` XML plist into a `ColorThemeData`.
enum ItermColorSchemeParser {
    static func parse(scheme: ItermColorSchemeMetadata, data: Data) throws -> ColorThemeData {
        let plistObject: Any
        do {
            plistObject = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        } catch {
            throw ItermColorSchemeError.invalidPlist("Theme plist was invalid: \(error.localizedDescription)")
        }

        guard let root = plistObject as? [String: Any] else {
            throw ItermColorSchemeError.invalidPlist("Theme file root was not a dictionary.")
        }

        let background = try readColor(from: root, key: "Background Color")
        let foreground = try readColor(from: root, key: "Foreground Color")
        let cursor = try readColor(from: root, key: "Cursor Color")
        let selection = try readColor(from: root, key: "Selection Color")

        var ansi = [RGBColor]()
        ansi.reserveCapacity(16)
        for index in 0..<16 {
            ansi.append(try readColor(from: root, key: "Ansi \(index) Color"))
        }

        return ColorThemeData(
            id: scheme.id,
            name: scheme.name,
            isDark: background.luminance < 0.5,
            isCustom: true,
            foreground: foreground,
            background: background,
            cursor: cursor,
            selection: selection,
            black: ansi[0],
            red: ansi[1],
            green: ansi[2],
            yellow: ansi[3],
            blue: ansi[4],
            magenta: ansi[5],
            cyan: ansi[6],
            white: ansi[7],
            brightBlack: ansi[8],
            brightRed: ansi[9],
            brightGreen: ansi[10],
            brightYellow: ansi[11],
            brightBlue: ansi[12],
            brightMagenta: ansi[13],
            brightCyan: ansi[14],
            brightWhite: ansi[15]
        )
    }

    private static func readColor(from root: [String: Any], key: String) throws -> RGBColor {
        guard let raw = root[key] else {
            throw ItermColorSchemeError.invalidPlist("Missing \(key).")
        }
        guard let dict = raw as? [String: Any] else {
            throw ItermColorSchemeError.invalidPlist("\(key) was not a color dictionary.")
        }
        let red = try readNumber(from: dict, key: "Red Component", defaultValue: 0)
        let green = try readNumber(from: dict, key: "Green Component", defaultValue: 0)
        let blue = try readNumber(from: dict, key: "Blue Component", defaultValue: 0)
        let alpha = try readNumber(from: dict, key: "Alpha Component", defaultValue: 1)
        return RGBColor(red: red, green: green, blue: blue, alpha: alpha)
    }

    private static func readNumber(from dict: [String: Any], key: String, defaultValue: Double) throws -> Double {
        guard let raw = dict[key] else {
            return defaultValue
        }
        if let number = raw as? NSNumber {
            return number.doubleValue
        }
        if let string = raw as? String, let parsed = Double(string.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return parsed
        }
        throw ItermColorSchemeError.invalidPlist("\(key) was not a number.")
    }
}

/// Network transport abstraction so live catalog loading is testable without hitting GitHub.
protocol ItermColorSchemeTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

struct URLSessionItermColorSchemeTransport: ItermColorSchemeTransport {
    let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw ItermColorSchemeError.network("Could not reach GitHub: \(error.localizedDescription)")
        }
        guard let http = response as? HTTPURLResponse else {
            throw ItermColorSchemeError.network("Unexpected non-HTTP response from GitHub.")
        }
        return (data, http)
    }
}

/// Fetches, searches, and downloads live `.itermcolors` themes from `mbadolato/iTerm2-Color-Schemes`.
/// Only used by the companion app; the keyboard extension never makes network requests.
actor ItermColorSchemeService {
    static let shared = ItermColorSchemeService()

    private static let schemesPathPrefix = "schemes/"
    private static let schemesPathSuffix = ".itermcolors"
    private static let treeURL = URL(string: "https://api.github.com/repos/mbadolato/iTerm2-Color-Schemes/git/trees/master:schemes")!

    private let transport: ItermColorSchemeTransport
    private var cachedSchemes: [ItermColorSchemeMetadata]?
    private var pendingSchemes: Task<[ItermColorSchemeMetadata], Error>?
    private var cachedThemes = [String: ColorThemeData]()
    private var pendingThemes = [String: Task<ColorThemeData, Error>]()

    init(transport: ItermColorSchemeTransport = URLSessionItermColorSchemeTransport()) {
        self.transport = transport
    }

    /// Lists all `.itermcolors` entries from the upstream `schemes/` subtree.
    func listSchemes() async throws -> [ItermColorSchemeMetadata] {
        if let cachedSchemes {
            return cachedSchemes
        }
        if let pendingSchemes {
            return try await pendingSchemes.value
        }

        let transport = self.transport
        let task = Task<[ItermColorSchemeMetadata], Error> {
            try await Self.fetchSchemes(using: transport)
        }
        pendingSchemes = task
        do {
            let schemes = try await task.value
            cachedSchemes = schemes
            pendingSchemes = nil
            return schemes
        } catch {
            pendingSchemes = nil
            throw error
        }
    }

    /// Searches the live catalog by case-insensitive whitespace-separated name terms.
    func searchSchemes(_ query: String) async throws -> [ItermColorSchemeMetadata] {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return [] }
        let terms = normalized.split(whereSeparator: \.isWhitespace).map(String.init)
        let schemes = try await listSchemes()
        return schemes.filter { scheme in
            let lower = scheme.name.lowercased()
            return terms.allSatisfy(lower.contains)
        }
    }

    /// Downloads and parses a single `.itermcolors` scheme, sharing in-flight fetches and caching results.
    func loadTheme(for scheme: ItermColorSchemeMetadata) async throws -> ColorThemeData {
        if let cached = cachedThemes[scheme.path] {
            return cached
        }
        if let pending = pendingThemes[scheme.path] {
            return try await pending.value
        }

        let transport = self.transport
        let task = Task<ColorThemeData, Error> {
            try await Self.fetchTheme(scheme: scheme, using: transport)
        }
        pendingThemes[scheme.path] = task
        do {
            let theme = try await task.value
            cachedThemes[scheme.path] = theme
            pendingThemes[scheme.path] = nil
            return theme
        } catch {
            pendingThemes[scheme.path] = nil
            throw error
        }
    }

    private static func fetchSchemes(using transport: ItermColorSchemeTransport) async throws -> [ItermColorSchemeMetadata] {
        var request = URLRequest(url: treeURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("MonkeyBoard", forHTTPHeaderField: "User-Agent")

        let (data, http) = try await transport.data(for: request)
        guard http.statusCode == 200 else {
            throw ItermColorSchemeError.httpStatus(http.statusCode, "themes")
        }

        let decoded: Any
        do {
            decoded = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw ItermColorSchemeError.invalidCatalog("GitHub tree response was not valid JSON.")
        }
        guard let root = decoded as? [String: Any] else {
            throw ItermColorSchemeError.invalidCatalog("GitHub tree response was not an object.")
        }
        if root["truncated"] as? Bool == true {
            throw ItermColorSchemeError.invalidCatalog("GitHub tree response was truncated.")
        }
        guard let tree = root["tree"] as? [[String: Any]] else {
            throw ItermColorSchemeError.invalidCatalog("GitHub tree response did not include tree.")
        }

        var schemes = [ItermColorSchemeMetadata]()
        for item in tree {
            guard item["type"] as? String == "blob",
                  let path = item["path"] as? String,
                  path.hasSuffix(schemesPathSuffix) else {
                continue
            }
            schemes.append(.fromPath(schemesPathPrefix + path))
        }
        schemes.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return schemes
    }

    private static func fetchTheme(
        scheme: ItermColorSchemeMetadata,
        using transport: ItermColorSchemeTransport
    ) async throws -> ColorThemeData {
        var request = URLRequest(url: scheme.rawURL)
        request.setValue("MonkeyBoard", forHTTPHeaderField: "User-Agent")
        let (data, http) = try await transport.data(for: request)
        guard http.statusCode == 200 else {
            throw ItermColorSchemeError.httpStatus(http.statusCode, scheme.name)
        }
        return try ItermColorSchemeParser.parse(scheme: scheme, data: data)
    }
}
