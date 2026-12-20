import Foundation

// Evaluate the actual suggestion strip and delimiter correction, using only text to the left.
// Input is a held-out Topical-Chat conversations JSON file. See Keyboard/Words.md.
@main
struct PredictionBenchmark {
    struct Conversation: Decodable {
        struct Turn: Decodable { let message: String }
        let content: [Turn]
    }

    @MainActor
    static func main() throws {
        guard CommandLine.arguments.count == 2 else {
            print("Pass a held-out Topical-Chat conversation file. See Keyboard/Words.md.")
            exit(2)
        }
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        let conversations = try JSONDecoder().decode([String: Conversation].self, from: Data(contentsOf: url))
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let engine = Completions(userDictionary: UserDictionary(defaults: defaults, syncShared: false))
        var words = 0, nextHits = 0, prefixHits = 0, prefixes = 0
        var typos = 0, recovered = 0, wrong = 0, changed = 0, knownWords = 0
        var partials = 0, cleanHits = 0, typoHits = 0, available = 0
        var position = 0
        let known = SwipeLexicon.shared.commonWords
        for key in conversations.keys.sorted() {
            for turn in conversations[key]!.content {
                let message = turn.message.lowercased().replacingOccurrences(of: "’", with: "'")
                for match in message.matches(of: /[a-z]+(?:'[a-z]+)*/) {
                    let word = String(match.output)
                    let leading = String(message[..<match.range.lowerBound])
                    guard leading.last == " " else { continue }
                    position += 1
                    guard position.isMultiple(of: 20) else { continue }
                    // The leading space guarantees a boundary. The lexicon
                    // limits typed test words to 24 characters.
                    func context(_ typed: String) -> WordContext {
                        WordContext(before: leading + typed, after: "", selected: false, shift: .off)!
                    }
                    func suggestions(_ typed: String) -> [String] {
                        engine.suggestions(for: context(typed), autoCorrect: true).words.map { $0.lowercased() }
                    }
                    words += 1
                    if suggestions("").contains(word) { nextHits += 1 }
                    let bare = word.filter { $0 != "'" }
                    if bare.count > 1 {
                        prefixes += 1
                        if suggestions(String(bare.prefix(1))).dropFirst().contains(word) { prefixHits += 1 }
                    }
                    // Compare exactly the same four-letter prefixes, with and
                    // without transposing the last two taps. Leave at least
                    // two letters to complete, and skip unchanged swaps.
                    // Use actual letters from the source, without first
                    // introducing an apostrophe omission into both samples.
                    if bare.count >= 6, word.prefix(4).allSatisfy(\.isLetter) {
                        var prefix = Array(word.prefix(4))
                        if prefix[2] != prefix[3] {
                            partials += 1
                            if suggestions(String(prefix)).dropFirst().contains(word) { cleanHits += 1 }
                            prefix.swapAt(2, 3)
                            if suggestions(String(prefix)).dropFirst().contains(word) { typoHits += 1 }
                        }
                    }
                    // For known words, report miscorrections separately from missed corrections.
                    guard known[word] != nil else { continue }
                    knownWords += 1
                    if let fix = engine.correction(for: context(word)), fix.lowercased() != word { changed += 1 }
                    guard bare.count >= 3 else { continue }
                    var typo = Array(bare)
                    if word == bare {
                        let sample = position / 20
                        let index = (sample / 3) % (typo.count - 1)
                        switch sample % 3 {
                        case 0: typo.swapAt(index, index + 1)
                        case 1:
                            let row = Array(["qwertyuiop", "asdfghjkl", "zxcvbnm"].first { $0.contains(typo[index]) }!)
                            let column = row.firstIndex(of: typo[index])!
                            typo[index] = row[column + 1 < row.count ? column + 1 : column - 1]
                        default:
                            if bare.count == 3 { continue }
                            typo.remove(at: index)
                        }
                        guard String(typo) != word else { continue }
                    }
                    typos += 1
                    if suggestions(String(typo)).dropFirst().contains(word) { available += 1 }
                    if let fix = engine.correction(for: context(String(typo))) {
                        if fix.lowercased() == word { recovered += 1 } else { wrong += 1 }
                    }
                }
            }
        }
        print("Next word in top 3 \(nextHits)/\(words), one-letter completion in top 2 \(prefixHits)/\(prefixes)")
        print("Four-letter completion in top 2, clean \(cleanHits)/\(partials), transposed \(typoHits)/\(partials)")
        print("Intended correction in the strip \(available)/\(typos)")
        print("Synthetic typos \(typos), recovered \(recovered), wrong replacement \(wrong), changed known words \(changed)/\(knownWords)")
    }
}
