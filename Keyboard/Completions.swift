import UIKit

/// Maps lowercase ASCII letters and digits to their visual key centers on the active layout,
/// plus a layout-independent QWERTY fallback for spatial typo scoring.
struct KeyboardKeyMap: Equatable, Sendable {
    let pitch: CGFloat
    let rowHeight: CGFloat
    let centers: [Character: [CGPoint]]

    init(pitch: CGFloat, rowHeight: CGFloat, keys: [(Character, CGPoint)]) {
        self.pitch = max(1, pitch)
        self.rowHeight = max(1, rowHeight)
        var map = [Character: [CGPoint]]()
        for (char, center) in keys {
            map[char, default: []].append(center)
        }
        self.centers = map
    }

    func normalizedDistanceSquared(from point: CGPoint, to character: Character) -> Double? {
        guard let locations = centers[character], !locations.isEmpty else { return nil }
        var best = Double.infinity
        for center in locations {
            let dx = Double(point.x - center.x) / Double(pitch)
            let dy = Double(point.y - center.y) / Double(rowHeight)
            best = min(best, dx * dx + dy * dy)
        }
        return best
    }

    private static let qwertyCoordinates: [Character: (x: Double, y: Double)] = {
        let rows: [(String, Double)] = [
            ("1234567890", 0.0),
            ("qwertyuiop", 0.0),
            ("asdfghjkl", 0.5),
            ("zxcvbnm", 1.5)
        ]
        var coords = [Character: (Double, Double)]()
        for (rowIndex, (chars, offset)) in rows.enumerated() {
            for (colIndex, char) in chars.enumerated() {
                coords[char] = (Double(colIndex) + offset, Double(rowIndex))
            }
        }
        return coords
    }()

    static func qwertyDistanceSquared(_ a: Character, _ b: Character) -> Double {
        if a == b { return 0 }
        guard let pa = qwertyCoordinates[a], let pb = qwertyCoordinates[b] else { return 9.0 }
        let dx = pa.x - pb.x
        let dy = pa.y - pb.y
        return dx * dx + dy * dy
    }
}

/// Keep just enough context to revalidate a tap. Nothing is learned or persisted.
struct WordContext: Equatable {
    let prefix: String
    let previous: String
    let atEnd: Bool
    let canCorrect: Bool
    let shift: TypingState.Shift

    init?(before: String?, after: String?, selected: Bool, shift: TypingState.Shift) {
        guard !selected, after?.first.map(Self.tokenCharacter) != true else { return nil }
        let text = (before ?? "").suffix(80)
        let fragment = String(text.reversed().prefix(while: Self.tokenCharacter).reversed())
        guard fragment.count < 36 else { return nil }
        let digits = fragment.filter(\.isNumber).count
        if digits > 0 {
            let letters = fragment.filter(\.isLetter).count
            guard digits == 1, letters >= 1 else { return nil }
        }
        let leading = text.dropLast(fragment.count)
        // Never change a URL, identifier, address or a suffix inside a word.
        if let last = leading.last, !last.isWhitespace && !"([{\"“".contains(last) { return nil }
        prefix = fragment
        previous = String(leading.reversed().drop(while: { $0 == " " })
            .prefix(while: Self.wordCharacter).reversed()).lowercased()
        atEnd = after?.isEmpty != false
        canCorrect = atEnd || after?.first?.isWhitespace == true
        self.shift = shift
    }

    private static func wordCharacter(_ c: Character) -> Bool { c.isLetter || c == "'" || c == "’" }
    private static func tokenCharacter(_ c: Character) -> Bool { wordCharacter(c) || (c.isASCII && c.isNumber) }

    func styled(_ value: String) -> String {
        if shift == .locked || (prefix.count > 1 && prefix.uppercased() == prefix) {
            return value.uppercased()
        }
        if prefix.first?.isUppercase == true || (prefix.isEmpty && shift == .once) {
            return value.prefix(1).uppercased() + value.dropFirst()
        }
        return value
    }

    func edit(for completion: String) -> (deletions: Int, text: String) {
        let exactPrefix = completion.hasPrefix(prefix)
        let insertion = exactPrefix ? String(completion.dropFirst(prefix.count)) : completion
        return (exactPrefix ? 0 : prefix.count, insertion + (atEnd ? " " : ""))
    }
}

@MainActor
final class Completions {
    private lazy var checker = UITextChecker()
    private let following = [
        "i": ["am", "have", "will"], "i'm": ["going", "not", "in"], "can": ["you", "we", "I"],
        "thank": ["you", "everyone", "them"], "let": ["me", "us", "it"], "see": ["you", "the", "if"],
        "on": ["the", "my", "a"], "in": ["the", "a", "my"], "how": ["are", "do", "about"],
        "we": ["can", "are", "should"], "you": ["can", "are", "have"], "to": ["the", "be", "do"],
        "good": ["morning", "night", "luck"], "at": ["the", "home", "work"], "what": ["is", "do", "a"],
        "have": ["a", "to", "been"], "are": ["you", "we", "the"], "let's": ["meet", "go", "do"]
    ]
    private let common = """
    the to and you that this is have for with it be can are was will just from what when
    there they about would know should could thanks thank please need want where how does
    work working works here hello help helpful have having home hope happy good morning
    great going getting sorry sure sounds see soon send someone something today tomorrow
    tonight now later after before time through back right really ready again around
    meet meeting message keyboard monkey text typing number punctuation question
    """
        .split(whereSeparator: \.isWhitespace).map(String.init)
    private let suggestedContractions = [
        "ill": "I'll", "id": "I'd", "lets": "let's", "its": "it's",
        "well": "we'll", "were": "we're", "wed": "we'd"
    ]

    // Avoid turning real words (its, well, were, ill) into contractions. They
    // remain available to choose explicitly in the suggestion strip.
    private let substitutions = [
        "te": "the", "teh": "the", "thsi": "this", "adn": "and",
        "im": "I'm", "ive": "I've", "dont": "don't", "cant": "can't",
        "wont": "won't", "isnt": "isn't", "arent": "aren't", "doesnt": "doesn't",
        "didnt": "didn't", "youre": "you're", "theyre": "they're", "thats": "that's",
        "wouldnt": "wouldn't", "couldnt": "couldn't", "shouldnt": "shouldn't",
        "wasnt": "wasn't", "werent": "weren't", "hasnt": "hasn't", "havent": "haven't"
    ]

    private static let digitNeighbors: [Character: [Character]] = [
        "1": ["q"], "2": ["w", "q"], "3": ["e", "w"], "4": ["r", "e"], "5": ["t", "r"],
        "6": ["y", "t"], "7": ["u", "y"], "8": ["i", "u"], "9": ["o", "i"], "0": ["p", "o"]
    ]

    func correction(for context: WordContext) -> String? {
        correction(for: context, tapPoints: nil, keyMap: nil)
    }

    func correction(for context: WordContext, tapPoints: [CGPoint]?, keyMap: KeyboardKeyMap?) -> String? {
        let word = context.prefix
        guard context.canCorrect, (2...24).contains(word.count),
              word.dropFirst().allSatisfy({ $0.isLowercase || ($0.isASCII && $0.isNumber) }) else { return nil }
        let lower = word.lowercased()
        let activeTaps = tapPoints?.count == lower.count ? tapPoints : nil
        if word.contains(where: \.isNumber) {
            guard word.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
            if let recovered = recoverAccidentalDigit(lower, tapPoints: activeTaps, keyMap: keyMap) {
                return context.styled(recovered)
            }
            return nil
        }
        guard word.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
        if let replacement = substitutions[lower] { return context.styled(replacement) }
        guard lower.count > 2 else { return nil }
        let ranks = SwipeLexicon.shared.commonWords
        guard ranks[lower] == nil else { return nil }
        let range = NSRange(location: 0, length: lower.utf16.count)
        let language = "en_US"
        guard checker.rangeOfMisspelledWord(in: lower, range: range, startingAt: 0,
                                             wrap: false, language: language).location != NSNotFound else { return nil }
        let guesses = checker.guesses(forWordRange: range, in: lower, language: language) ?? []
        let likely = guesses.prefix(8).filter {
            $0.allSatisfy(\.isLetter) && Self.isSingleTypo(lower, $0.lowercased())
        }
        if let best = Self.rankedCandidates(for: lower, ranks: ranks, checkerGuesses: likely,
                                            tapPoints: activeTaps, keyMap: keyMap).first {
            return context.styled(best)
        }
        return likely.first.map(context.styled)
    }

    /// Recovers a word when a finger hits a number-row key instead of the top-row letter below it (e.g. "d9nt" -> "don't").
    private func recoverAccidentalDigit(_ lower: String, tapPoints: [CGPoint]? = nil, keyMap: KeyboardKeyMap? = nil) -> String? {
        let chars = Array(lower)
        let digitIndices = chars.indices.filter { chars[$0].isNumber }
        guard digitIndices.count == 1, chars.count >= 3,
              let index = digitIndices.first,
              var letters = Self.digitNeighbors[chars[index]] else { return nil }
        if let tapPoints, let keyMap, index < tapPoints.count {
            let point = tapPoints[index]
            letters.sort { a, b in
                (keyMap.normalizedDistanceSquared(from: point, to: a) ?? 9)
                    < (keyMap.normalizedDistanceSquared(from: point, to: b) ?? 9)
            }
        }
        let isInterior = index > 0 && index < chars.count - 1
        let maxRank = isInterior ? 12_000 : 3000
        let ranks = SwipeLexicon.shared.commonWords
        var best: (word: String, priority: Int, rank: Int)?
        for (priority, replacement) in letters.enumerated() {
            var candidate = chars
            candidate[index] = replacement
            let text = String(candidate)
            if let sub = substitutions[text] { return sub }
            if let rank = ranks[text], rank < maxRank {
                let better = best == nil || (priority, rank) < (best!.priority, best!.rank)
                if better { best = (text, priority, rank) }
            } else if isInterior, chars.count >= 4 {
                let range = NSRange(location: 0, length: text.utf16.count)
                if checker.rangeOfMisspelledWord(in: text, range: range, startingAt: 0,
                                                 wrap: false, language: "en_US").location == NSNotFound {
                    let better = best == nil || (priority, 10_000) < (best!.priority, best!.rank)
                    if better { best = (text, priority, 10_000) }
                }
            }
        }
        if let direct = best?.word { return direct }
        // For longer words with an interior accidental digit plus one missed/swapped letter
        // (e.g. "frg8ving" -> "forgiving"), recover the spelling after mapping the digit.
        if isInterior, chars.count >= 5 {
            for replacement in letters {
                var candidate = chars
                candidate[index] = replacement
                let text = String(candidate)
                if let recovered = Self.recoverSpelling(text, ranks: ranks, tapPoints: tapPoints, keyMap: keyMap) {
                    return recovered
                }
                let range = NSRange(location: 0, length: text.utf16.count)
                if let guesses = checker.guesses(forWordRange: range, in: text, language: "en_US") {
                    let single = guesses.prefix(6).filter {
                        $0.allSatisfy(\.isLetter) && Self.isSingleTypo(text, $0.lowercased())
                    }
                    if let familiar = single.first(where: { ranks[$0.lowercased()] != nil }) {
                        return familiar
                    }
                }
            }
        }
        return nil
    }

    static func recoverSpelling(_ word: String, ranks: [String: Int],
                                tapPoints: [CGPoint]? = nil, keyMap: KeyboardKeyMap? = nil) -> String? {
        rankedCandidates(for: word, ranks: ranks, checkerGuesses: [], tapPoints: tapPoints, keyMap: keyMap).first
    }

    /// Scores single-typo candidates from both UITextChecker and the local English word list
    /// using actual touch-point distances (or QWERTY key proximity) combined with word frequency.
    static func rankedCandidates(for word: String, ranks: [String: Int], checkerGuesses: [String],
                                 tapPoints: [CGPoint]? = nil, keyMap: KeyboardKeyMap? = nil) -> [String] {
        let bytes = Array(word.utf8)
        let chars = Array(word)
        guard chars.count >= 3, bytes.count == chars.count,
              bytes.allSatisfy({ (97...122).contains($0) }),
              ranks[word] == nil else { return [] }
        let activeTaps = tapPoints?.count == chars.count ? tapPoints : nil
        let maxLexiconRank = word.count == 3 ? 1_500 : 12_000
        let maxSubDistanceSquared = activeTaps != nil ? 2.6 : 2.25
        var scored = [String: Double]()

        func frequencyCost(for value: String) -> Double {
            if let rank = ranks[value] {
                return 0.22 * log(Double(rank + 15))
            }
            return 2.35
        }

        func substitutionDistanceSquared(at index: Int, from typed: Character, to replacement: Character) -> Double {
            if let activeTaps, let keyMap, let d2 = keyMap.normalizedDistanceSquared(from: activeTaps[index], to: replacement) {
                return d2
            }
            return KeyboardKeyMap.qwertyDistanceSquared(typed, replacement)
        }

        func substitutionSpatialCost(at index: Int, from typed: Character, rawDistanceSquared: Double) -> Double {
            let clamped = min(rawDistanceSquared, 3.2)
            if let activeTaps, let keyMap,
               let typedD2 = keyMap.normalizedDistanceSquared(from: activeTaps[index], to: typed) {
                return 1.1 * (clamped - min(typedD2, 3.2))
            }
            return 0.85 * clamped
        }

        func record(_ value: String, spatialCost: Double) {
            let total = spatialCost + frequencyCost(for: value)
            if let existing = scored[value], existing <= total { return }
            scored[value] = total
        }

        // 1. Score UITextChecker single-typo guesses with spatial + frequency cost.
        for guess in checkerGuesses {
            let lowerGuess = guess.lowercased()
            guard lowerGuess != word else { continue }
            let guessChars = Array(lowerGuess)
            let spatialCost: Double
            var rawProximity = 0.0
            if guessChars.count == chars.count {
                let diffs = chars.indices.filter { chars[$0] != guessChars[$0] }
                if diffs.count == 1, let idx = diffs.first {
                    let d2 = substitutionDistanceSquared(at: idx, from: chars[idx], to: guessChars[idx])
                    rawProximity = d2
                    spatialCost = substitutionSpatialCost(at: idx, from: chars[idx], rawDistanceSquared: d2)
                } else if diffs.count == 2, diffs[1] == diffs[0] + 1,
                          chars[diffs[0]] == guessChars[diffs[1]], chars[diffs[1]] == guessChars[diffs[0]] {
                    spatialCost = 0.55
                } else {
                    continue
                }
            } else if guessChars.count == chars.count + 1 {
                spatialCost = word.count == 3 ? 0.95 : 0.72
            } else if guessChars.count + 1 == chars.count {
                spatialCost = 0.68
            } else {
                continue
            }
            if ranks[lowerGuess] != nil || (rawProximity < 2.1 && spatialCost < 1.8) {
                record(lowerGuess, spatialCost: spatialCost)
            }
        }

        // 2. Local lexicon single-edit recovery (substitutions, transpositions, insertions, deletions).
        func considerLexicon(_ candidate: [UInt8], spatialCost: Double, maxRank: Int = maxLexiconRank) {
            let value = String(decoding: candidate, as: UTF8.self)
            guard let rank = ranks[value], rank < maxRank else { return }
            record(value, spatialCost: spatialCost)
        }

        for i in 0..<bytes.count {
            var candidate = bytes
            // Adjacent-key substitution weighted by tap distance delta (relative to typed key) or QWERTY proximity.
            let typedChar = chars[i]
            for letter in UInt8(97)...122 where letter != bytes[i] {
                let replacement = Character(UnicodeScalar(letter))
                let d2 = substitutionDistanceSquared(at: i, from: typedChar, to: replacement)
                guard d2 <= maxSubDistanceSquared else { continue }
                candidate[i] = letter
                let cost = substitutionSpatialCost(at: i, from: typedChar, rawDistanceSquared: d2)
                considerLexicon(candidate, spatialCost: cost)
            }
            candidate[i] = bytes[i]

            // Adjacent transposition (e.g. "teh" -> "the").
            if i + 1 < bytes.count {
                candidate.swapAt(i, i + 1)
                considerLexicon(candidate, spatialCost: 0.55)
                candidate.swapAt(i, i + 1)
            }

            // Duplicate or adjacent fat-finger extra character deletion (e.g. "helllo" -> "hello", "tghis" -> "this").
            if bytes.count >= 4 {
                let isDuplicate = (i > 0 && bytes[i] == bytes[i - 1])
                let adjacentLeft = i > 0 && KeyboardKeyMap.qwertyDistanceSquared(chars[i], chars[i - 1]) <= 1.5
                let adjacentRight = i + 1 < chars.count && KeyboardKeyMap.qwertyDistanceSquared(chars[i], chars[i + 1]) <= 1.5
                if isDuplicate || adjacentLeft || adjacentRight {
                    candidate.remove(at: i)
                    considerLexicon(candidate, spatialCost: isDuplicate ? 0.50 : 0.78)
                }
            }
        }

        // Dropped-letter insertion (e.g. "ctually" -> "actually", "frgiving" -> "forgiving").
        let insertionMaxRank = word.count == 3 ? 600 : maxLexiconRank
        let insertionCost = word.count == 3 ? 0.95 : 0.70
        for i in 0...bytes.count {
            var candidate = bytes
            candidate.insert(97, at: i)
            for letter in UInt8(97)...122 {
                candidate[i] = letter
                considerLexicon(candidate, spatialCost: insertionCost, maxRank: insertionMaxRank)
            }
        }

        return scored.sorted { lhs, rhs in
            if abs(lhs.value - rhs.value) > 0.0001 { return lhs.value < rhs.value }
            return (ranks[lhs.key] ?? Int.max) < (ranks[rhs.key] ?? Int.max)
        }.map(\.key)
    }

    // A stray tap on the period next to Space can join two prose words.
    // Require an ordinary sentence, two familiar words and a function word
    // on the right. Keep filenames, addresses, and multi-dot tokens literal.
    func accidentalPeriod(in before: String) -> (original: String, replacement: String)? {
        let token = String(before.suffix(40).reversed().prefix { !$0.isWhitespace }.reversed())
        let pair = token.split(separator: ".", omittingEmptySubsequences: false)
        guard pair.count == 2, pair[0].count >= 2, token.count < 40,
              pair[0].first?.isLowercase == true,
              pair[0].allSatisfy(\.isLetter),
              let rank = SwipeLexicon.shared.commonWords[String(pair[0])], rank < 3000,
              ["the", "a", "an", "not", "is", "was", "and", "with", "to", "for", "that", "my", "your", "this"].contains(String(pair[1])),
              before.dropLast(token.count).dropLast().last?.isLetter == true else { return nil }
        return (token, pair.joined(separator: " "))
    }

    static func isSingleTypo(_ word: String, _ suggestion: String) -> Bool {
        let same = zip(word, suggestion).prefix(while: { $0 == $1 }).count
        let a = word.dropFirst(same), b = suggestion.dropFirst(same)
        guard a != b else { return false }
        if a.count != b.count {
            return a.dropFirst() == b || b.dropFirst() == a
        }
        return a.dropFirst() == b.dropFirst() ||
            (a.prefix(2).elementsEqual(b.prefix(2).reversed()) && a.dropFirst(2) == b.dropFirst(2))
    }

    struct Suggestions: Equatable {
        let words: [String]
        let autoCorrectIndex: Int?
    }

    func suggestions(for context: WordContext) -> [String] {
        suggestions(for: context, autoCorrect: false).words
    }

    func suggestions(for context: WordContext, autoCorrect: Bool,
                     tapPoints: [CGPoint]? = nil, keyMap: KeyboardKeyMap? = nil) -> Suggestions {
        let raw = context.prefix
        if raw.isEmpty {
            let defaults = context.shift == .off ? ["the", "I", "and"] : ["I", "The", "I'm"]
            return Suggestions(words: (following[context.previous] ?? defaults).map(context.styled),
                               autoCorrectIndex: nil)
        }

        let prefix = raw.lowercased()
        let activeTaps = tapPoints?.count == prefix.count ? tapPoints : nil
        let pending = autoCorrect ? correction(for: context, tapPoints: activeTaps, keyMap: keyMap) : nil
        var words = [raw]
        func append(_ value: String) {
            let word = context.styled(value)
            if words.count < 3, !word.isEmpty, !words.contains(where: { $0.lowercased() == word.lowercased() }) {
                words.append(word)
            }
        }
        if raw.contains(where: \.isNumber) {
            if let recovered = recoverAccidentalDigit(prefix, tapPoints: activeTaps, keyMap: keyMap) { append(recovered) }
            let autoCorrectIndex = pending.flatMap { word in
                words.dropFirst().firstIndex(where: { $0.lowercased() == word.lowercased() })
            }
            return Suggestions(words: words, autoCorrectIndex: autoCorrectIndex)
        }
        if let value = substitutions[prefix] ?? suggestedContractions[prefix] { append(value) }
        for word in (following[context.previous] ?? []) + common where word.hasPrefix(prefix) { append(word) }
        if let pending, !pending.isEmpty, pending != raw,
           !words.dropFirst().contains(where: { $0.lowercased() == pending.lowercased() }) {
            if words.count < 3 {
                words.append(pending)
            } else {
                words[2] = pending
            }
        }
        if words.count < 3 {
            let range = NSRange(prefix.startIndex..., in: prefix)
            let language = "en_US"
            let matches = checker.completions(forPartialWordRange: range, in: prefix, language: language)
            for word in (matches ?? []).prefix(5) { append(word) }
            if words.count < 3, prefix.count >= 2,
               checker.rangeOfMisspelledWord(in: prefix, range: range, startingAt: 0, wrap: false, language: language).location != NSNotFound {
                let guesses = checker.guesses(forWordRange: range, in: prefix, language: language) ?? []
                let likely = guesses.prefix(8).filter {
                    $0.allSatisfy(\.isLetter) && Self.isSingleTypo(prefix, $0.lowercased())
                }
                for candidate in Self.rankedCandidates(for: prefix, ranks: SwipeLexicon.shared.commonWords,
                                                       checkerGuesses: likely, tapPoints: activeTaps, keyMap: keyMap).prefix(3) {
                    append(candidate)
                }
                for guess in guesses.prefix(4) { append(guess) }
            }
        }
        let autoCorrectIndex = pending.flatMap { word in
            words.dropFirst().firstIndex(where: { $0.lowercased() == word.lowercased() })
        }
        return Suggestions(words: words, autoCorrectIndex: autoCorrectIndex)
    }
}

final class SuggestionBar: UIView {
    var onChoose: ((WordContext, String) -> Void)?
    let completions = Completions()
    private var context: WordContext?
    private var autoCorrect = false
    private var lastTapPoints: [CGPoint]?
    private var lastKeyMap: KeyboardKeyMap?
    private var showingSwipe = false
    private var updateTask: Task<Void, Never>?
    private var displayedTitles = [String]()
    private var selectedIndex: Int?
    private var autoCorrectIndex: Int?
    private let stack = UIStackView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        stack.frame = bounds
        stack.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        stack.distribution = .fillEqually
        stack.isHidden = true
        addSubview(stack)
        for index in 0..<3 {
            let button = UIButton(type: .system)
            button.accessibilityIdentifier = "completion.\(index)"
            button.titleLabel?.font = .systemFont(ofSize: 14)
            button.titleLabel?.numberOfLines = 1
            button.titleLabel?.lineBreakMode = .byTruncatingTail
            button.titleLabel?.adjustsFontSizeToFitWidth = false
            button.setTitleColor(.label, for: .normal)
            stack.addArrangedSubview(button)
            if index > 0 {
                let divider = UIView()
                divider.backgroundColor = .separator
                divider.isUserInteractionEnabled = false
                divider.translatesAutoresizingMaskIntoConstraints = false
                button.addSubview(divider)
                NSLayoutConstraint.activate([
                    divider.leadingAnchor.constraint(equalTo: button.leadingAnchor),
                    divider.widthAnchor.constraint(equalToConstant: 0.5),
                    divider.heightAnchor.constraint(equalTo: button.heightAnchor, multiplier: 0.52),
                    divider.centerYAnchor.constraint(equalTo: button.centerYAnchor)
                ])
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        applyConsistentFonts()
    }

    func showSwipe(_ insertion: SwipeInsertion, choose: @escaping (Int) -> Void) {
        updateTask?.cancel()
        showingSwipe = true
        display(insertion.choices, selected: insertion.index, choose: choose)
    }

    func update(_ newContext: WordContext?, autoCorrect: Bool = false,
                tapPoints: [CGPoint]? = nil, keyMap: KeyboardKeyMap? = nil) {
        guard showingSwipe || newContext != context || autoCorrect != self.autoCorrect
                || tapPoints != lastTapPoints || keyMap != lastKeyMap else { return }
        showingSwipe = false
        context = newContext
        self.autoCorrect = autoCorrect
        lastTapPoints = tapPoints
        lastKeyMap = keyMap
        updateTask?.cancel()
        stack.isUserInteractionEnabled = false
        guard let newContext else {
            stack.isHidden = true
            return
        }
        updateTask = Task { [weak self] in
            // Coalesce typing bursts before consulting the system dictionary.
            try? await Task.sleep(for: .milliseconds(55))
            guard !Task.isCancelled, let self else { return }
            let result = completions.suggestions(for: newContext, autoCorrect: autoCorrect,
                                                 tapPoints: tapPoints, keyMap: keyMap)
            display(result.words, quoteFirst: !newContext.prefix.isEmpty,
                    autoCorrect: result.autoCorrectIndex) { [weak self] index in
                self?.onChoose?(newContext, result.words[index])
            }
        }
    }

    private func display(_ words: [String], quoteFirst: Bool = false, selected: Int? = nil,
                         autoCorrect: Int? = nil, choose: @escaping (Int) -> Void) {
        stack.isHidden = false
        selectedIndex = selected
        autoCorrectIndex = autoCorrect
        displayedTitles = words.prefix(stack.arrangedSubviews.count).enumerated().map { index, word in
            quoteFirst && index == 0 ? "“\(word)”" : word
        }
        for (index, view) in stack.arrangedSubviews.enumerated() {
            guard let button = view as? UIButton else { continue }
            button.isHidden = index >= displayedTitles.count
            guard !button.isHidden else { continue }
            let word = words[index]
            let literal = quoteFirst && index == 0
            let isSelected = index == selected
            let isAutoCorrect = index == autoCorrect
            button.setTitle(displayedTitles[index], for: .normal)
            button.setTitleColor(isSelected ? UIColor { style in
                style.userInterfaceStyle == .dark ? .systemMint : UIColor(red: 0, green: 0.39, blue: 0.35, alpha: 1)
            } : .label, for: .normal)
            let action = literal || isSelected ? "Keep" : (selected == nil ? "Insert" : "Replace with")
            button.accessibilityLabel = "\(action) \(word)"
            button.accessibilityHint = isAutoCorrect ? "Applied on space" : nil
            button.removeAction(identifiedBy: .init("choose"), for: .touchUpInside)
            button.addAction(UIAction(identifier: .init("choose")) { _ in choose(index) }, for: .touchUpInside)
        }
        applyConsistentFonts()
        stack.isUserInteractionEnabled = true
    }

    private func fontWeight(at index: Int) -> UIFont.Weight {
        if index == autoCorrectIndex { return .bold }
        if index == selectedIndex { return .semibold }
        return .regular
    }

    private func applyConsistentFonts() {
        let visibleCount = min(displayedTitles.count, stack.arrangedSubviews.count)
        guard visibleCount > 0 else { return }
        let height = bounds.height > 0 ? bounds.height : 32
        let baseSize = min(14.5, max(12, (height * 0.44 * 2).rounded() / 2))
        var scale: CGFloat = 1
        if bounds.width > 0 {
            let slotWidth = max(24, bounds.width / CGFloat(visibleCount) - 10)
            for index in 0..<visibleCount {
                let font = UIFont.systemFont(ofSize: baseSize, weight: fontWeight(at: index))
                let textWidth = (displayedTitles[index] as NSString).size(withAttributes: [.font: font]).width
                if textWidth > slotWidth, textWidth > 0 {
                    scale = min(scale, slotWidth / textWidth)
                }
            }
        }
        let fittedSize = max(11, (baseSize * max(0.78, scale) * 2).rounded(.down) / 2)
        for (index, view) in stack.arrangedSubviews.enumerated() {
            guard let button = view as? UIButton, index < visibleCount else { continue }
            button.titleLabel?.font = .systemFont(ofSize: fittedSize, weight: fontWeight(at: index))
        }
    }
}
