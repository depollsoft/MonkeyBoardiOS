import UIKit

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
    private let suggestedContractions = [
        "ill": "I'll", "id": "I'd", "lets": "let's", "its": "it's",
        "well": "we'll", "were": "we're", "wed": "we'd"
    ]

    // Avoid turning real words (its, well, were, ill, lets, wed) into contractions.
    // They remain available to choose explicitly in the suggestion strip.
    private let substitutions = [
        "te": "the", "teh": "the", "thsi": "this", "adn": "and", "alot": "a lot",
        "im": "I'm", "ive": "I've", "dont": "don't", "cant": "can't",
        "wont": "won't", "isnt": "isn't", "arent": "aren't", "doesnt": "doesn't",
        "didnt": "didn't", "youre": "you're", "youd": "you'd", "youll": "you'll", "youve": "you've",
        "theyre": "they're", "theyd": "they'd", "theyll": "they'll", "theyve": "they've",
        "weve": "we've", "hes": "he's", "shes": "she's", "thats": "that's", "thatll": "that'll",
        "theres": "there's", "whats": "what's", "heres": "here's", "whos": "who's", "hows": "how's",
        "itll": "it'll", "aint": "ain't",
        "wouldnt": "wouldn't", "couldnt": "couldn't", "shouldnt": "shouldn't", "mustnt": "mustn't",
        "wasnt": "wasn't", "werent": "weren't", "hasnt": "hasn't", "havent": "haven't", "hadnt": "hadn't"
    ]

    // Keep common short developer terms and chat abbreviations literal when pressing Space.
    private static let protectedTerms: Set<String> = [
        "git", "vim", "cpu", "gpu", "api", "cli", "ssh", "sql", "url", "pdf", "png", "jpg",
        "svg", "xml", "css", "dom", "npm", "pip", "zsh", "tar", "zip", "ios", "mac", "app",
        "dev", "sdk", "tls", "dns", "tcp", "udp", "vpn", "ram", "rom", "ssd", "usb", "led",
        "rgb", "csv", "tsv", "yml", "env", "uid", "pid", "tty", "pty", "pwd", "cwd", "dir",
        "tmp", "var", "opt", "bin", "lib", "src", "doc", "log", "err", "ack", "eof", "nan",
        "nil", "int", "str", "vec", "ptr", "ref", "mut", "pub", "def", "idk", "imo", "tbh",
        "fyi", "brb", "afk", "wip", "ngl", "pto", "sus"
    ]

    private static let digitNeighbors: [Character: [Character]] = [
        "1": ["q"], "2": ["w", "q"], "3": ["e", "w"], "4": ["r", "e"], "5": ["t", "r"],
        "6": ["y", "t"], "7": ["u", "y"], "8": ["i", "u"], "9": ["o", "i"], "0": ["p", "o"]
    ]

    // Normalized QWERTY key centers matching KeyboardLayout's row stagger.
    private static let keyPositions: [UInt8: (x: Double, y: Double)] = {
        let rows: [(y: Double, offset: Double, chars: String)] = [
            (0, 0.5, "qwertyuiop"),
            (1, 1.0, "asdfghjkl"),
            (2, 2.0, "zxcvbnm")
        ]
        var map = [UInt8: (x: Double, y: Double)]()
        for row in rows {
            for (i, byte) in row.chars.utf8.enumerated() {
                map[byte] = (row.offset + Double(i), row.y)
            }
        }
        return map
    }()

    private static let adjacentKeys: [UInt8: [UInt8]] = {
        var map = [UInt8: [UInt8]]()
        for (a, posA) in keyPositions {
            var neighbors = [UInt8]()
            for (b, posB) in keyPositions where a != b {
                if hypot(posA.x - posB.x, posA.y - posB.y) <= 1.45 {
                    neighbors.append(b)
                }
            }
            map[a] = neighbors
        }
        return map
    }()

    private static func keyDistance(_ a: UInt8, _ b: UInt8) -> Double {
        guard let pa = keyPositions[a], let pb = keyPositions[b] else { return 5.0 }
        return hypot(pa.x - pb.x, pa.y - pb.y)
    }

    func correction(for context: WordContext) -> String? {
        let word = context.prefix
        guard context.canCorrect else { return nil }
        if word == "i" { return "I" }
        guard (2...24).contains(word.count),
              word.dropFirst().allSatisfy({ $0.isLowercase || ($0.isASCII && $0.isNumber) }) else { return nil }
        let lower = word.lowercased()
        if word.contains(where: \.isNumber) {
            guard word.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
            if let recovered = recoverAccidentalDigit(lower) {
                return context.styled(recovered)
            }
            return nil
        }
        guard word.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
        if let replacement = substitutions[lower] { return context.styled(replacement) }
        guard lower.count > 2, !Self.protectedTerms.contains(lower) else { return nil }
        let ranks = SwipeLexicon.shared.commonWords
        guard ranks[lower] == nil else { return nil }
        guard let best = bestSpellingFix(for: lower, ranks: ranks) else { return nil }
        return context.styled(best)
    }

    /// Scores single-typo candidates from both UITextChecker and the local frequency lexicon
    /// using QWERTY key proximity and word frequency.
    private func bestSpellingFix(for lower: String, ranks: [String: Int]) -> String? {
        guard lower.count > 2, ranks[lower] == nil, !Self.protectedTerms.contains(lower) else { return nil }
        let range = NSRange(location: 0, length: lower.utf16.count)
        let language = "en_US"
        guard checker.rangeOfMisspelledWord(in: lower, range: range, startingAt: 0,
                                             wrap: false, language: language).location != NSNotFound else { return nil }
        var scored = [String: (word: String, score: Double)]()
        func consider(_ candidate: String, rank: Int?) {
            let candidateLower = candidate.lowercased()
            guard let cost = Self.typoCost(lower, candidateLower) else { return }
            if lower.count == 3 {
                guard let rank, rank < 1_500 else { return }
                let score = cost + 0.24 * log(Double(rank + 10))
                if let existing = scored[candidateLower], existing.score <= score { return }
                scored[candidateLower] = (candidate, score)
                return
            }
            let penalty = rank.map { 0.24 * log(Double($0 + 10)) } ?? 2.50
            let score = cost + penalty
            if let existing = scored[candidateLower], existing.score <= score { return }
            scored[candidateLower] = (candidate, score)
        }
        let guesses = checker.guesses(forWordRange: range, in: lower, language: language) ?? []
        for guess in guesses.prefix(8) where guess.allSatisfy({ $0.isASCII && $0.isLetter }) {
            consider(guess, rank: ranks[guess.lowercased()])
        }
        for candidate in Self.localSpellingCandidates(lower, ranks: ranks) {
            consider(candidate, rank: ranks[candidate])
        }
        let ranked = scored.values.sorted { $0.score < $1.score }
        guard let top = ranked.first else { return nil }
        if lower.count == 3 {
            // Require both high confidence and separation from runner-up on 3-letter typos
            // so ambiguous inputs like "hwo" (how/who) or "onw" (one/now) are not silently forced.
            guard top.score < 2.25 else { return nil }
            if ranked.count > 1, ranked[1].score - top.score < 0.34 { return nil }
            return top.word
        }
        guard top.score < 3.25 else { return nil }
        return top.word
    }

    /// Recovers a word when a finger hits a number-row key instead of the top-row letter below it (e.g. "d9nt" -> "don't").
    private func recoverAccidentalDigit(_ lower: String) -> String? {
        let chars = Array(lower)
        let digitIndices = chars.indices.filter { chars[$0].isNumber }
        guard digitIndices.count == 1, chars.count >= 3,
              let index = digitIndices.first,
              let letters = Self.digitNeighbors[chars[index]] else { return nil }
        let isInterior = index > 0 && index < chars.count - 1
        let maxRank = isInterior ? 8000 : 3000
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
        return best?.word
    }

    private static func localSpellingCandidates(_ word: String, ranks: [String: Int]) -> [String] {
        guard word.count >= 3, ranks[word] == nil else { return [] }
        let bytes = Array(word.utf8)
        let maxRank = bytes.count == 3 ? 1_500 : 6_000
        var seen = Set<String>()
        func collect(_ candidate: [UInt8]) {
            let value = String(decoding: candidate, as: UTF8.self)
            if let rank = ranks[value], rank < maxRank { seen.insert(value) }
        }
        for i in 0...bytes.count {
            var candidate = bytes
            if i + 1 < bytes.count {
                candidate.swapAt(i, i + 1)
                collect(candidate)
                candidate = bytes
            }
            if i < bytes.count {
                if let neighbors = adjacentKeys[bytes[i]] {
                    for neighbor in neighbors {
                        candidate[i] = neighbor
                        collect(candidate)
                    }
                    candidate = bytes
                }
                if bytes.count >= 4 {
                    let isDouble = (i > 0 && bytes[i] == bytes[i - 1]) || (i + 1 < bytes.count && bytes[i] == bytes[i + 1])
                    let isAdjacent = (i > 0 && keyDistance(bytes[i], bytes[i - 1]) <= 1.45)
                        || (i + 1 < bytes.count && keyDistance(bytes[i], bytes[i + 1]) <= 1.45)
                    if isDouble || isAdjacent {
                        candidate.remove(at: i)
                        collect(candidate)
                        candidate = bytes
                    }
                }
            }
            if bytes.count >= 4 {
                candidate.insert(97, at: i)
                for letter in UInt8(97)...122 {
                    candidate[i] = letter
                    collect(candidate)
                }
            }
        }
        return Array(seen)
    }

    static func recoverSpelling(_ word: String, ranks: [String: Int]) -> String? {
        var best: (word: String, score: Double)?
        for value in localSpellingCandidates(word, ranks: ranks) {
            guard let rank = ranks[value], let cost = typoCost(word, value) else { continue }
            let score = cost + 0.24 * log(Double(rank + 10))
            if best == nil || score < best!.score { best = (value, score) }
        }
        return best?.word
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

    static func typoCost(_ word: String, _ suggestion: String) -> Double? {
        let a = Array(word.utf8), b = Array(suggestion.utf8)
        guard a != b else { return nil }
        let same = zip(a, b).prefix(while: { $0 == $1 }).count
        if a.count == b.count {
            if same + 1 < a.count && a[same] == b[same + 1] && a[same + 1] == b[same] &&
                a[(same + 2)...] == b[(same + 2)...] {
                return 0.30
            }
            if a[(same + 1)...] == b[(same + 1)...] {
                let d = keyDistance(a[same], b[same])
                if d <= 1.45 { return 0.46 + 0.14 * d }
                if d <= 2.3 { return 1.30 }
                return 2.40
            }
            return nil
        }
        if b.count == a.count + 1 {
            guard a[same...] == b[(same + 1)...] else { return nil }
            let doubled = (same > 0 && b[same] == b[same - 1]) || (same + 1 < b.count && b[same] == b[same + 1])
            if doubled { return 0.46 }
            return a.count == 3 ? 1.15 : 0.72
        }
        if a.count == b.count + 1 {
            guard a[(same + 1)...] == b[same...] else { return nil }
            let doubled = (same > 0 && a[same] == a[same - 1]) || (same + 1 < a.count && a[same] == a[same + 1])
            if doubled { return 0.44 }
            let adjacent = (same > 0 && keyDistance(a[same], a[same - 1]) <= 1.45)
                || (same + 1 < a.count && keyDistance(a[same], a[same + 1]) <= 1.45)
            return adjacent ? 0.72 : 2.35
        }
        return nil
    }

    static func isSingleTypo(_ word: String, _ suggestion: String) -> Bool {
        typoCost(word, suggestion) != nil
    }

    struct Suggestions: Equatable {
        let words: [String]
        let autoCorrectIndex: Int?
    }

    func suggestions(for context: WordContext) -> [String] {
        suggestions(for: context, autoCorrect: false).words
    }

    func suggestions(for context: WordContext, autoCorrect: Bool) -> Suggestions {
        let raw = context.prefix
        if raw.isEmpty {
            let defaults = context.shift == .off ? ["the", "I", "and"] : ["I", "The", "I'm"]
            return Suggestions(words: (following[context.previous] ?? defaults).map(context.styled),
                               autoCorrectIndex: nil)
        }

        let prefix = raw.lowercased()
        let pending = autoCorrect ? correction(for: context) : nil
        var words = [raw]
        func append(_ value: String) {
            let word = context.styled(value)
            if words.count < 3, !word.isEmpty, !words.contains(where: { $0.lowercased() == word.lowercased() }) {
                words.append(word)
            }
        }
        if raw.contains(where: \.isNumber) {
            if let recovered = recoverAccidentalDigit(prefix) { append(recovered) }
            let autoCorrectIndex = pending.flatMap { word in
                words.dropFirst().firstIndex(where: { $0.lowercased() == word.lowercased() })
            }
            return Suggestions(words: words, autoCorrectIndex: autoCorrectIndex)
        }
        if let value = substitutions[prefix] ?? suggestedContractions[prefix] { append(value) }
        for word in following[context.previous] ?? [] where word.hasPrefix(prefix) { append(word) }
        if prefix == "hel" { append("hello") }

        let lexicon = SwipeLexicon.shared
        // Show the exact spelling fix that Space would apply so autocorrection never surprises the user.
        if let pending, !pending.isEmpty, pending != raw {
            if !words.dropFirst().contains(where: { $0.lowercased() == pending.lowercased() }) {
                if words.count < 3 {
                    words.append(pending)
                } else {
                    words[2] = pending
                }
            }
        } else if !autoCorrect, prefix.count >= 3, lexicon.commonWords[prefix] == nil,
                  let fix = bestSpellingFix(for: prefix, ranks: lexicon.commonWords) {
            append(fix)
        }

        let lexiconMatches = lexicon.completions(forPrefix: prefix, limit: 6)
        for match in lexiconMatches { append(match.word) }

        if words.count < 3 {
            let range = NSRange(prefix.startIndex..., in: prefix)
            let language = "en_US"
            if lexiconMatches.isEmpty, prefix.count >= 2,
               checker.rangeOfMisspelledWord(in: prefix, range: range, startingAt: 0, wrap: false, language: language).location != NSNotFound {
                let guesses = checker.guesses(forWordRange: range, in: prefix, language: language) ?? []
                let ranked = guesses.prefix(6).sorted { a, b in
                    let ra = lexicon.commonWords[a.lowercased()] ?? Int.max
                    let rb = lexicon.commonWords[b.lowercased()] ?? Int.max
                    return ra < rb
                }
                for guess in ranked.prefix(3) { append(guess) }
            }
            if words.count < 3 {
                let matches = checker.completions(forPartialWordRange: range, in: prefix, language: language) ?? []
                let sorted = matches.prefix(20).sorted { a, b in
                    let ra = lexicon.commonWords[a.lowercased()] ?? Int.max
                    let rb = lexicon.commonWords[b.lowercased()] ?? Int.max
                    if ra != rb { return ra < rb }
                    return a.count < b.count
                }
                for word in sorted.prefix(5) { append(word) }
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

    func update(_ newContext: WordContext?, autoCorrect: Bool = false) {
        guard showingSwipe || newContext != context || autoCorrect != self.autoCorrect else { return }
        showingSwipe = false
        context = newContext
        self.autoCorrect = autoCorrect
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
            let result = completions.suggestions(for: newContext, autoCorrect: autoCorrect)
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
