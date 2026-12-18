import UIKit

/// Keep just enough context to revalidate a tap. Nothing is learned or persisted.
struct WordContext: Equatable {
    let prefix: String
    let previous: String
    let atEnd: Bool
    let shift: TypingState.Shift

    init?(before: String?, after: String?, selected: Bool, shift: TypingState.Shift) {
        guard !selected, after?.first.map(Self.wordCharacter) != true else { return nil }
        let text = (before ?? "").suffix(80)
        let fragment = String(text.reversed().prefix(while: Self.wordCharacter).reversed())
        guard fragment.count < 36 else { return nil }
        let leading = text.dropLast(fragment.count)
        // Never change a URL, identifier, address or a suffix inside a word.
        if let last = leading.last, !last.isWhitespace && !"([{\"“".contains(last) { return nil }
        prefix = fragment
        previous = String(leading.reversed().drop(while: { $0 == " " })
            .prefix(while: Self.wordCharacter).reversed()).lowercased()
        atEnd = after?.isEmpty != false
        self.shift = shift
    }

    private static func wordCharacter(_ c: Character) -> Bool { c.isLetter || c == "'" || c == "’" }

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
    private let contractions = [
        "im": "I'm", "ive": "I've", "ill": "I'll", "id": "I'd", "dont": "don't",
        "cant": "can't", "wont": "won't", "isnt": "isn't", "youre": "you're",
        "didnt": "didn't", "lets": "let's", "thats": "that's", "its": "it's"
    ]

    /// Only correct a completed, plainly cased word at the end of a field.
    /// Leave names with internal capitals, acronyms and code-like tokens alone.
    func correction(for context: WordContext) -> String? {
        let word = context.prefix
        guard context.atEnd, (3...24).contains(word.count),
              word.allSatisfy({ $0.isASCII && $0.isLetter }),
              word.dropFirst().allSatisfy(\.isLowercase) else { return nil }
        let lower = word.lowercased()
        if lower == "teh" { return context.styled("the") }
        let range = NSRange(location: 0, length: lower.utf16.count)
        let language = "en_US"
        guard checker.rangeOfMisspelledWord(in: lower, range: range, startingAt: 0,
                                              wrap: false, language: language).location != NSNotFound,
              let guess = checker.guesses(forWordRange: range, in: lower, language: language)?.first,
              guess.allSatisfy(\.isLetter), Self.isSingleTypo(lower, guess.lowercased()) else { return nil }
        return context.styled(guess)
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

    func suggestions(for context: WordContext) -> [String] {
        let raw = context.prefix
        if raw.isEmpty {
            let defaults = context.shift == .off ? ["the", "I", "and"] : ["I", "The", "I'm"]
            return (following[context.previous] ?? defaults).map(context.styled)
        }

        let prefix = raw.lowercased()
        var words = [raw]
        func append(_ value: String) {
            let word = context.styled(value)
            if words.count < 3, !word.isEmpty, !words.contains(where: { $0.lowercased() == word.lowercased() }) {
                words.append(word)
            }
        }
        if let value = contractions[prefix] { append(value) }
        for word in (following[context.previous] ?? []) + common where word.hasPrefix(prefix) { append(word) }
        guard words.count < 3 else { return words }
        let range = NSRange(prefix.startIndex..., in: prefix)
        let language = "en_US"
        let matches = checker.completions(forPartialWordRange: range, in: prefix, language: language)
        for word in (matches ?? []).prefix(5) { append(word) }
        if words.count < 3, prefix.count >= 2,
           checker.rangeOfMisspelledWord(in: prefix, range: range, startingAt: 0, wrap: false, language: language).location != NSNotFound {
            let guesses = checker.guesses(forWordRange: range, in: prefix, language: language)
            for guess in (guesses ?? []).prefix(4) { append(guess) }
        }
        return words
    }
}

final class SuggestionBar: UIView {
    var onChoose: ((WordContext, String) -> Void)?
    let completions = Completions()
    private var context: WordContext?
    private var showingSwipe = false
    private var updateTask: Task<Void, Never>?
    private let stack = UIStackView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        stack.frame = bounds
        stack.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        stack.distribution = .fillEqually
        addSubview(stack)
        for index in 0..<3 {
            let button = UIButton(type: .system)
            button.accessibilityIdentifier = "completion.\(index)"
            button.titleLabel?.font = .preferredFont(forTextStyle: .body)
            button.titleLabel?.adjustsFontSizeToFitWidth = true
            button.titleLabel?.minimumScaleFactor = 0.72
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
                    divider.heightAnchor.constraint(equalToConstant: 24),
                    divider.centerYAnchor.constraint(equalTo: button.centerYAnchor)
                ])
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func showSwipe(_ insertion: SwipeInsertion, choose: @escaping (Int) -> Void) {
        updateTask?.cancel()
        showingSwipe = true
        display(insertion.choices, selected: insertion.index, choose: choose)
    }

    func update(_ newContext: WordContext?) {
        guard showingSwipe || newContext != context else { return }
        showingSwipe = false
        context = newContext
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
            let words = completions.suggestions(for: newContext)
            display(words, quoteFirst: !newContext.prefix.isEmpty) { [weak self] index in
                self?.onChoose?(newContext, words[index])
            }
        }
    }

    private func display(_ words: [String], quoteFirst: Bool = false, selected: Int? = nil,
                         choose: @escaping (Int) -> Void) {
        stack.isHidden = false
        for (index, view) in stack.arrangedSubviews.enumerated() {
            guard let button = view as? UIButton else { continue }
            button.isHidden = index >= words.count
            guard !button.isHidden else { continue }
            let word = words[index]
            let literal = quoteFirst && index == 0
            button.setTitle(literal ? "“\(word)”" : word, for: .normal)
            button.setTitleColor(index == selected ? UIColor { style in
                style.userInterfaceStyle == .dark ? .systemMint : UIColor(red: 0, green: 0.39, blue: 0.35, alpha: 1)
            } : .label, for: .normal)
            button.titleLabel?.font = .preferredFont(forTextStyle: index == selected ? .headline : .body)
            let action = literal || index == selected ? "Keep" : (selected == nil ? "Insert" : "Replace with")
            button.accessibilityLabel = "\(action) \(word)"
            button.removeAction(identifiedBy: .init("choose"), for: .touchUpInside)
            button.addAction(UIAction(identifier: .init("choose")) { _ in choose(index) }, for: .touchUpInside)
        }
        stack.isUserInteractionEnabled = true
    }
}
