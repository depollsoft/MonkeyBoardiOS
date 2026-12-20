import Foundation

/// Match spoken repairs on words, before discarding discourse fillers. Speech
/// often turns the same pause into a comma, a full stop, a dash or nothing.
enum DictationRepairs {
    private struct Word {
        let text: String
        let key: String

        init(_ text: String) {
            self.text = text
            key = text.lowercased().replacingOccurrences(of: "’", with: "'")
                .trimmingCharacters(in: .punctuationCharacters)
        }

        var paused: Bool { text.last.map { ",.;:!?…".contains($0) } == true }
        var isName: Bool { text.first?.isUppercase == true && !restarts.contains(key) }
        var beginsThought: Bool { ["i'll", "i'm", "we'll", "we're"].contains(key) }
        var isMeridiem: Bool { ["am", "pm", "a.m", "p.m", "o'clock"].contains(key) }

        var value: Value? {
            if key.drop(while: { "$£€¥".contains($0) }).first?.isNumber == true || numbers.contains(key) { return .number }
            if days.contains(key) { return .day }
            if colors.contains(key) { return .color }
            if ["left", "right", "straight"].contains(key) { return .direction }
            if ["small", "medium", "large"].contains(key) { return .size }
            return nil
        }
    }

    private enum Value { case number, day, color, direction, size }
    private static let numbers: Set<String> = [
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven",
        "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen",
        "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety", "noon", "midnight"
    ]
    private static let days: Set<String> = [
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "today", "tomorrow", "yesterday"
    ]
    private static let colors: Set<String> = [
        "red", "orange", "yellow", "green", "blue", "purple", "pink", "gray", "grey", "black", "white", "brown"
    ]
    private static let anchors: Set<String> = [
        "at", "on", "in", "to", "for", "with", "from", "by", "about", "into", "of",
        "the", "a", "an", "my", "your", "our", "their", "this", "that", "next", "last"
    ]
    private static let restarts: Set<String> = [
        "i", "i'm", "i'll", "i'd", "i've", "we", "we're", "we'll", "we'd", "we've",
        "let's", "lets", "you", "you're", "they", "they're", "he", "she", "it", "it's",
        "there", "there's", "can", "could", "should", "would", "do", "don't",
        "never", "stop", "skip", "cancel", "tell", "ask", "send", "thank", "stay", "text"
    ]
    private static let literalPreceders: Set<String> = [
        "don't", "dont", "not", "never", "to", "won't", "wont", "can't", "cant", "cannot",
        "shouldn't", "shouldnt", "wouldn't", "wouldnt", "didn't", "didnt", "please",
        "can", "will", "would", "could", "should", "must", "might", "may", "let's", "lets", "say", "said",
        "always", "ever", "just", "sometimes", "often", "i", "you", "they", "we", "he", "she", "word", "phrase"
    ]

    private enum Cue { case reset, repair, ambiguous }

    /// Prefer the longest cue, e.g. "actually, no. Make that" is one repair.
    private static func cue(in words: ArraySlice<Word>) -> (kind: Cue, length: Int)? {
        guard let first = words.first,
              ["scratch", "never", "forget", "start", "nevermind", "or", "actually", "no", "wait", "sorry",
               "i", "make", "correction"].contains(first.key),
              !first.text.hasPrefix("“"), !first.text.hasPrefix("\"") else { return nil }
        let pair = words.prefix(2).map(\.key).joined(separator: " ")
        if ["scratch that", "never mind", "forget that", "start over"].contains(pair) { return (.reset, 2) }
        if first.key == "nevermind" { return (.reset, 1) }
        if pair == "or rather" { return (.repair, 2) }
        let intro = words.prefix(3).prefix { ["actually", "no", "wait", "sorry"].contains($0.key) }
        let next = words.dropFirst(intro.count).prefix(2).map(\.key).joined(separator: " ")
        if next == "i mean" || next == "i meant" || next == "make that" || (next == "make it" && !intro.isEmpty) {
            return (.repair, intro.count + 2)
        }
        if first.key == "correction" { return (.repair, 1) }
        guard !intro.isEmpty, !intro.dropFirst().contains(where: { $0.key == first.key }) else { return nil }
        return (intro.count > 1 ? .repair : .ambiguous, intro.count)
    }

    static func resolve(_ text: String) -> String {
        text.components(separatedBy: "\n").map { line in
            // Dashes often abut both the cue and the replacement ("milk—no, wait—bread").
            let line = line.replacingOccurrences(
                of: #"(?i)\h*[—–]\h*(?=(?:no|actually|wait|sorry|i mean|scratch that|make that)\b)|(?<=\b(?:no|wait|sorry|actually|mean|meant))\h*[—–]\h*"#,
                with: ", ", options: .regularExpression
            )
            let words = line.split(whereSeparator: \.isWhitespace).map { Word(String($0)) }
            var result = [Word]()
            var i = 0
            while i < words.count {
                if let previous = result.last, previous.value == .day, result.count >= 3,
                   words[i].beginsThought, !previous.paused {
                    // "Meet Monday no Tuesday I'll bring coffee scratch that ..."
                    // The new clause must not erase the corrected appointment.
                    result[result.count - 1] = Word(previous.text + ".")
                }
                if let previous = result.last, let cue = cue(in: words[i...]) {
                    let end = i + cue.length
                    let cueWords = words[i..<end]
                    let after = words[end...]
                    // A period immediately before a cue frequently belongs to the abandoned
                    // phrase. Search before its final word, never across an earlier sentence.
                    let start = result.dropLast().lastIndex { DictationSpacing.endsSentence($0.text) }.map { $0 + 1 } ?? 0
                    let clause = result[start...]
                    let resetValue = previous.value != nil && previous.value == after.first?.value
                    let resetName = previous.isName && after.first?.isName == true && after.count == 1
                    if cue.kind == .reset && !resetValue && !resetName {
                        if isReset(in: clause, marker: words[i], after: after) {
                            result.removeSubrange(start...)
                            i = end
                            continue
                        }
                    } else if let replacement = replacement(in: clause, cue: cue.kind, words: cueWords, after: after) {
                        // A short value can correct an earlier slot ("add two people, make
                        // that three"). Preserve the words between that value and the cue.
                        if replacement.upperBound < result.count, let first = after.first {
                            let suffix = String(first.text.reversed().prefix(while: \.isPunctuation).reversed())
                            let tail = previous.text.dropLast(previous.text.reversed().prefix(while: \.isPunctuation).count)
                            result[replacement.lowerBound] = Word(String(first.text.dropLast(suffix.count)))
                            result[result.count - 1] = Word(tail + suffix)
                            i = end + 1
                        } else {
                            let replaced = result[replacement.lowerBound]
                            result.removeSubrange(replacement)
                            i = end
                            if let first = after.first, let time = correctedTime(first, replacing: replaced) {
                                result.append(time)
                                i += 1
                            }
                        }
                        continue
                    }
                }
                result.append(words[i])
                i += 1
            }
            return result.map(\.text).joined(separator: " ")
        }.joined(separator: "\n")
    }

    private static func isReset(in clause: ArraySlice<Word>, marker: Word, after: ArraySlice<Word>) -> Bool {
        guard let last = clause.last,
              last.paused || (!literalPreceders.contains(last.key) && !last.beginsThought) else { return false }
        if marker.key == "scratch" { return true }
        if marker.key == "start" && last.paused { return true }
        guard let next = after.first else { return false }
        // "I'll start over tomorrow" and "never mind the details" are ordinary
        // speech. A weaker reset needs an actual restart to follow it.
        return restarts.contains(next.key) || next.key == clause.first?.key || (last.paused && !anchors.contains(next.key))
    }

    /// Speech sometimes renders "four thirty" as 430. Only restore the colon
    /// if the speaker is explicitly replacing an already formatted clock time.
    private static func correctedTime(_ word: Word, replacing old: Word) -> Word? {
        guard old.key.contains(":"), old.value == .number, (3...4).contains(word.key.count),
              word.key.allSatisfy(\.isNumber), let hour = Int(word.key.dropLast(2)), hour < 24,
              let minutes = Int(word.key.suffix(2)), minutes < 60 else { return nil }
        return Word(word.key.dropLast(2) + ":" + word.text.dropFirst(word.key.count - 2))
    }

    /// A correction must point at something in the unfinished thought. Short
    /// cues such as "no" also occur in ordinary sentences, so require a match
    /// on the value, name, repeated phrase, or a clear change of plan.
    private static func replacement(
        in clause: ArraySlice<Word>, cue: Cue, words: ArraySlice<Word>, after: ArraySlice<Word>
    ) -> Range<Int>? {
        guard let last = clause.last, let first = after.first, let marker = words.first,
              !first.key.isEmpty, !last.key.isEmpty else { return nil }
        let end = clause.endIndex
        let paused = last.paused || words.last?.paused == true
        let next = after.dropFirst().first
        let repeatsStart = clause.count > 1 && clause.first?.key == first.key && next != nil
        let restart = restarts.contains(first.key) && next != nil
        let anchor = anchors.contains(first.key) ? clause.suffix(6).lastIndex { $0.key == first.key } : nil
        let value = first.value.flatMap { kind in clause.suffix(7).lastIndex { $0.value == kind } }
        let names = first.isName && last.isName && clause.count > 1

        if marker.key == "i" {
            if ["it", "that", "to", "what", "this", "well", "every"].contains(first.key) || last.key == "what" { return nil }
            if !paused && !repeatsStart && restart { return nil }
        }
        if !last.paused && ["i'm", "am", "so", "feel", "said", "say", "says", "saying",
                            "is", "it's", "there's", "that's", "have", "has", "was", "are", "were"].contains(last.key) {
            return nil
        }
        if words.last?.key == "no" && first.key == "longer" { return nil }
        if cue == .ambiguous {
            let changeOfPlan = marker.key == "actually" && first.key == "let's"
            guard value != nil || names || anchor != nil || repeatsStart || changeOfPlan else { return nil }
            if marker.key == "wait" && !paused { return nil }
            // "Actually, Wednesday works better" is a new clause, not a
            // replacement for just "Tuesday". Keep it intact when unsure.
            if !first.paused, let next, ["is", "was", "has", "had", "works", "will", "can", "would",
                                         "does", "did", "needs", "wants"].contains(next.key) { return nil }
            if after.count > 4 && !after.prefix(4).contains(where: { $0.paused || $0.beginsThought })
                && !repeatsStart && !changeOfPlan {
                return nil
            }
        }

        if let anchor { return anchor..<end }
        if restart || repeatsStart { return clause.startIndex..<end }
        if let value {
            // Keep a shared unit or meridiem unless the replacement repeats it.
            // A code or phone number can span multiple consecutive numeric tokens.
            var start = value
            if first.value == .number, next?.value == .number {
                while start > clause.startIndex, clause[start - 1].value == .number, !clause[start - 1].paused {
                    start -= 1
                }
            }
            if last.isMeridiem && value == end - 2 {
                return next?.isMeridiem == true ? start..<end : value..<(value + 1)
            }
            if value == end - 1 || next?.key == clause[value + 1].key { return start..<end }
            if next == nil || first.paused { return value..<(value + 1) }
            // "three oranges, actually four bananas" has no matching unit.
            return nil
        }
        if names, clause.count > 2, clause[end - 2].isName, next?.isName == true {
            return (end - 2)..<end
        }
        if names { return (end - 1)..<end }
        if marker.key == "make" || marker.key == "correction" || cue != .repair { return nil }
        // Allow an explicit short edit such as "coffee, I mean tea". Don't
        // splice an unrelated sentence onto the final word.
        guard next == nil || first.paused || (paused && after.count <= 3) else { return nil }
        return (end - 1)..<end
    }
}
