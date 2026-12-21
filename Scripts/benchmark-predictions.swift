import Foundation

// Evaluate the actual suggestion strip and delimiter correction, using only text to the left.
// Input is a held-out Topical-Chat conversations JSON file. See Keyboard/Words.md.
@main
struct PredictionBenchmark {
    struct Conversation: Decodable {
        struct Turn: Decodable { let message: String }
        let content: [Turn]
    }

    // Fixed seed and sorted inputs make both runs visit the same edits. Vary
    // the location independently of the edit, including the final letter.
    struct Edits {
        private var state: UInt64

        init(seed: UInt64 = 0x4d4b_454e) { state = seed }

        mutating func index(_ count: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 32) % UInt64(count))
        }

        mutating func vary(_ letters: inout [Character], allowShort: Bool = false) -> Bool {
            let kind = index(5)
            let i = index(letters.count - (kind == 0 ? 1 : 0))
            switch kind {
            case 0: letters.swapAt(i, i + 1)
            case 1:
                guard letters.count > 3 || allowShort else { return false }
                letters.remove(at: i)
            case 2: letters.insert(letters[i], at: i)
            default:
                let neighbors = Array("abcdefghijklmnopqrstuvwxyz").filter {
                    $0 != letters[i] && KeyboardKeyMap.qwertyDistanceSquared($0, letters[i]) <= 1.3
                }
                let letter = neighbors[index(neighbors.count)]
                if kind == 3 { letters[i] = letter }
                else { letters.insert(letter, at: i + index(2)) }
            }
            return true
        }

        // Keep an unchanged letter between slips so one cannot undo
        // the other. Exclude edits such as swapping identical keys.
        mutating func twoSlips(in word: String) -> String? {
            let letters = Array(word)
            guard letters.count >= 6 else { return nil }
            let pivot = 2 + index(letters.count - 4)
            var left = Array(letters[..<pivot]), right = Array(letters[(pivot + 1)...])
            guard vary(&left, allowShort: true), vary(&right, allowShort: true),
                  !left.elementsEqual(letters[..<pivot]),
                  !right.elementsEqual(letters[(pivot + 1)...]) else { return nil }
            let typed = String(left + [letters[pivot]] + right)
            return typed != word ? typed : nil
        }
    }

    // Supply points inside the keys that actually produced the input.
    // Jitter depends on position only. It cannot reveal the desired letter.
    struct TouchSample {
        let map: KeyboardKeyMap

        init() {
            let rows = [("qwertyuiop", 0.0), ("asdfghjkl", 0.5), ("zxcvbnm", 1.5)]
            var keys = [(Character, CGPoint)]()
            for (row, pair) in rows.enumerated() {
                for (column, letter) in pair.0.enumerated() {
                    keys.append((letter, CGPoint(x: (Double(column) + pair.1) * 39, y: Double(row * 48))))
                }
            }
            map = KeyboardKeyMap(pitch: 39, rowHeight: 48, keys: keys)
        }

        func points(for text: String, sample: Int) -> [CGPoint]? {
            var rng = Edits(seed: UInt64(sample))
            var points = [CGPoint]()
            for ch in text {
                guard let center = map.centers[ch]?.first else { return nil }
                let dx = CGFloat(rng.index(67) - 33) / 100
                let dy = CGFloat(rng.index(67) - 33) / 100
                points.append(CGPoint(x: center.x + dx * map.pitch, y: center.y + dy * map.rowHeight))
            }
            return points
        }
    }

    @MainActor
    static func main() throws {
        let flags = Set(CommandLine.arguments.dropFirst(2))
        guard CommandLine.arguments.count >= 2, flags.isSubset(of: ["--varied", "--taps", "--show-changes"]) else {
            print("Pass a held-out Topical-Chat conversation file. See Keyboard/Words.md for optional flags.")
            exit(2)
        }
        let varied = flags.contains("--varied")
        let taps = flags.contains("--taps") ? TouchSample() : nil
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        let conversations = try JSONDecoder().decode([String: Conversation].self, from: Data(contentsOf: url))
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let engine = Completions(userDictionary: UserDictionary(defaults: defaults, syncShared: false))
        var words = 0, nextHits = 0, prefixHits = 0, prefixes = 0
        var typos = 0, recovered = 0, wrong = 0, changed = 0, knownWords = 0
        var partials = 0, cleanHits = 0, typoHits = 0, available = 0
        var edits = Edits(), doubleEdits = Edits()
        var doubles = 0, doublesShown = 0, doublesCorrect = 0, doublesWrong = 0
        var uncommonWords = 0, uncommonChanged = 0
        var position = 0
        let known = SwipeLexicon.shared.commonWords
        for key in conversations.keys.sorted() {
            for turn in conversations[key]!.content {
                let message = turn.message.lowercased().replacingOccurrences(of: "’", with: "'")
                for match in message.matches(of: /[a-z]+(?:'[a-z]+)*/) {
                    let word = String(match.output)
                    let leading = String(message[..<match.range.lowerBound])
                    guard leading.last == " " || (varied && leading.isEmpty) else { continue }
                    position += 1
                    guard position.isMultiple(of: 20) else { continue }
                    // Each sampled word starts at a boundary. The lexicon
                    // limits typed test words to 24 characters.
                    func context(_ typed: String) -> WordContext {
                        WordContext(before: leading + typed, after: "", selected: false, shift: .off)!
                    }
                    func suggestions(_ typed: String) -> [String] {
                        engine.suggestions(for: context(typed), autoCorrect: true,
                                           tapPoints: taps?.points(for: typed, sample: position), keyMap: taps?.map)
                            .words.map { $0.lowercased() }
                    }
                    func correction(_ typed: String) -> String? {
                        engine.correction(for: context(typed), tapPoints: taps?.points(for: typed, sample: position),
                                          keyMap: taps?.map)
                    }
                    words += 1
                    if suggestions("").contains(word) { nextHits += 1 }
                    let bare = word.filter { $0 != "'" }
                    if bare.count > 1 {
                        prefixes += 1
                        if suggestions(String(bare.prefix(1))).dropFirst().contains(word) { prefixHits += 1 }
                    }
                    // Compare exactly the same four-letter prefixes, with and
                    // without transposing adjacent taps. Leave at least
                    // two letters to complete, and skip unchanged swaps.
                    // Use actual letters from the source, without first
                    // introducing an apostrophe omission into both samples.
                    if bare.count >= 6, word.prefix(4).allSatisfy(\.isLetter) {
                        var prefix = Array(word.prefix(4))
                        let swap = varied ? edits.index(3) : 2
                        if prefix[swap] != prefix[swap + 1] {
                            partials += 1
                            if suggestions(String(prefix)).dropFirst().contains(word) { cleanHits += 1 }
                            prefix.swapAt(swap, swap + 1)
                            if suggestions(String(prefix)).dropFirst().contains(word) { typoHits += 1 }
                        }
                    }
                    // Measure unmodified words before filtering to the common
                    // dictionary. Uncommon names and slang can be vulnerable.
                    guard word.count <= 24 else { continue }
                    let common = known[word] != nil
                    if common { knownWords += 1 } else { uncommonWords += 1 }
                    if let fix = correction(word), fix.lowercased() != word {
                        if common { changed += 1 } else { uncommonChanged += 1 }
                        if flags.contains("--show-changes") {
                            print("Changed sample \(position / 20) \(word) → \(fix)")
                        }
                    }
                    guard common else { continue }
                    if varied, word == bare, let typed = doubleEdits.twoSlips(in: word) {
                        doubles += 1
                        if suggestions(typed).dropFirst().contains(word) { doublesShown += 1 }
                        if let fix = correction(typed) {
                            if fix.lowercased() == word { doublesCorrect += 1 } else { doublesWrong += 1 }
                        }
                    }
                    guard bare.count >= 3 else { continue }
                    var typo = Array(bare)
                    if word == bare && varied {
                        guard edits.vary(&typo), String(typo) != word else { continue }
                    } else if word == bare {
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
                    if let fix = correction(String(typo)) {
                        if fix.lowercased() == word { recovered += 1 } else { wrong += 1 }
                    }
                }
            }
        }
        print("Changed uncommon words \(uncommonChanged)/\(uncommonWords)")
        if varied {
            print("Two slips in longer words \(doubles), in strip \(doublesShown), recovered \(doublesCorrect), wrong replacement \(doublesWrong)")
        }
        print("Next word in top 3 \(nextHits)/\(words), one-letter completion in top 2 \(prefixHits)/\(prefixes)")
        print("Four-letter completion in top 2, clean \(cleanHits)/\(partials), transposed \(typoHits)/\(partials)")
        print("Intended correction in the strip \(available)/\(typos)")
        print("Synthetic typos \(typos), recovered \(recovered), wrong replacement \(wrong), changed known words \(changed)/\(knownWords)")
    }
}
