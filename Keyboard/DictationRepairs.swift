import Foundation

/// Match spoken repairs on words, before discarding discourse fillers. Speech
/// often turns the same pause into a comma, a full stop, a dash or nothing.
enum DictationRepairs {
    private struct Word {
        let text: String
        let key: String

        init(_ text: String) {
            self.text = text
            key = DictationSpacing.isLiteralToken(text) ? text : text.lowercased()
                .replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: .punctuationCharacters)
        }

        var paused: Bool { text.last.map { ",.;:!?…".contains($0) } == true }
        // Only these marks move with a corrected phrase. A percent sign,
        // a currency symbol and the final dot of "p.m." belong to the value.
        var trailingMarks: String {
            let marks = String(text.reversed().prefix { ",.;:!?…".contains($0) }.reversed())
            if (key == "p.m" || key == "a.m") && marks.first == "." { return String(marks.dropFirst()) }
            return marks
        }

        var withoutMarks: String { String(text.dropLast(trailingMarks.count)) }

        var isName: Bool {
            text.first?.isUppercase == true && value == nil && !isMeridiem && !restarts.contains(key)
        }
        var beginsThought: Bool { ["i'll", "i'm", "we'll", "we're"].contains(key) }
        var isMeridiem: Bool { ["am", "pm", "a.m", "p.m", "o'clock"].contains(key) }
        var isDayPart: Bool { ["morning", "afternoon", "evening", "night"].contains(key) }

        var numericMarker: Character? {
            if let first = text.first, "$£€¥".contains(first) { return first }
            if withoutMarks.hasSuffix("%") { return "%" }
            return key.contains(":") ? ":" : nil
        }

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
        "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety",
        "hundred", "thousand", "million", "billion", "noon", "midnight"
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

    private enum Cue { case reset, repair, chained, ambiguous }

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
        return (intro.count > 1 ? .chained : .ambiguous, intro.count)
    }

    /// Keep the range of each quotation, including its delimiters and any
    /// line breaks, so cleanup and model validation agree on what was said.
    static func quotations(in text: String) -> [Substring] {
        let pairs: [Character: Character] = ["“": "”", "‘": "’", "\"": "\"", "'": "'"]
        var spans = [Substring]()
        var open: (start: String.Index, closing: Character)?
        for index in text.indices {
            let char = text[index]
            guard "\"'“”‘’".contains(char) else { continue }
            let previous = index == text.startIndex ? nil : text[text.index(before: index)]
            let next = text[text.index(after: index)...].first
            if (char == "'" || char == "’") && previous?.isLetter == true && next?.isLetter == true {
                continue // don't, we'll, O'Neil
            }
            if let quote = open {
                guard char == quote.closing else { continue }
                spans.append(text[quote.start...index])
                open = nil
            } else if let end = pairs[char], previous?.isLetter != true && previous?.isNumber != true {
                open = (index, end)
            }
        }
        if let open { spans.append(text[open.start...]) }
        return spans
    }

    /// Never let a spoken edit execute inside a quotation or reach across it.
    static func editOutsideQuotes(_ text: String, using edit: (String) -> String) -> String {
        func apply(_ part: Substring) -> String {
            guard !part.isEmpty else { return "" }
            let value = edit(part.trimmingCharacters(in: .whitespaces))
            return (part.first == " " ? " " : "") + value + (part.last == " " ? " " : "")
        }
        var result = ""
        var start = text.startIndex
        for quote in quotations(in: text) {
            result += apply(text[start..<quote.startIndex])
            result += quote
            start = quote.endIndex
        }
        return result + apply(text[start...])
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
                    if cue.kind == .reset && isLiteralVerb(in: clause) {
                        result.append(contentsOf: cueWords)
                        i = end
                        continue
                    }
                    if cue.kind == .reset && !resetValue && !resetName {
                        if isReset(in: clause, cue: cueWords, after: after) {
                            result.removeSubrange(start...)
                            i = end
                            continue
                        }
                    } else if let replacement = replacement(in: clause, cue: cue.kind, words: cueWords, after: after) {
                        // A short value can correct an earlier slot ("add two people, make
                        // that three"). Preserve the words between that value and the cue.
                        if replacement.upperBound < result.count {
                            i = replaceValue(replacement, in: &result, from: after)
                        } else {
                            let replaced = result[replacement.lowerBound]
                            result.removeSubrange(replacement)
                            i = end
                            if let first = after.first, let time = correctedTime(first, replacing: replaced) {
                                result.append(time)
                                i += 1
                            } else if let first = after.first, first.value == .day, !first.paused,
                                      after.dropFirst().first?.beginsThought == true {
                                // Only a repaired day can terminate this thought. An ordinary
                                // "By next Friday I'll..." must stay in a single clause.
                                result.append(Word(first.text + "."))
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

    /// Consume the unit only if it is actually repeated. "Three people"
    /// should leave "to the call" intact just like a bare "three" does.
    private static func replaceValue(_ range: Range<Int>, in result: inout [Word], from after: ArraySlice<Word>) -> Int {
        let number = leadingValue(in: after)
        var oldEnd = range.upperBound
        var newEnd = number.endIndex
        while oldEnd < result.endIndex, newEnd < after.endIndex, !after[newEnd - 1].paused,
              result[oldEnd].key == after[newEnd].key {
            oldEnd += 1
            newEnd += 1
        }

        // If the rest is explicitly replaced ("Friday at four" → "Tuesday
        // at five"), let the normal scan take the new phrase in full.
        if oldEnd == result.endIndex || (oldEnd > range.upperBound && newEnd < after.endIndex
            && anchors.contains(result[oldEnd - 1].key) && !after[newEnd - 1].paused) {
            result.removeSubrange(range.lowerBound...)
            return after.startIndex
        }

        let value = after[..<newEnd]
        let finalWord = after[newEnd - 1]
        let tail = result[result.count - 1]
        let marks = finalWord.trailingMarks
        let retained = tail.withoutMarks
        result[result.count - 1] = Word(retained.hasSuffix(".") && marks == "." ? retained : retained + marks)
        var corrected = Array(value.dropLast())
        let time = value.count == 1 && tail.isMeridiem ? correctedTime(finalWord, replacing: tail) : nil
        corrected.append(Word((time ?? finalWord).withoutMarks))
        result.replaceSubrange(range.lowerBound..<oldEnd, with: corrected)
        return newEnd
    }

    /// In “could you very gently scratch that spot”, the subject still
    /// governs the verb even though several modifiers intervene.
    private static func isLiteralVerb(in clause: ArraySlice<Word>) -> Bool {
        let preceding = clause.reversed().drop { word in
            !word.paused && ((word.key.hasSuffix("ly") && !word.isName)
                || ["very", "quite", "still", "rather", "sometimes"].contains(word.key))
        }
        guard let word = preceding.first else { return true }
        return !word.paused && (literalPreceders.contains(word.key) || word.beginsThought)
    }

    private static func isReset(in clause: ArraySlice<Word>, cue: ArraySlice<Word>, after: ArraySlice<Word>) -> Bool {
        let explicit = cue.first?.key == "scratch" || cue.first?.key == "start"
        if explicit && (after.isEmpty || cue.last?.paused == true) { return true }
        // Without a pause after the cue, require a restart. Otherwise "that"
        // can introduce an object, even at the start of a new sentence.
        guard let next = after.first else { return false }
        if next.key == clause.first?.key || restarts.contains(next.key) { return true }
        return explicit && after.count > 1 &&
            ["buy", "get", "take", "bring", "call", "go", "book", "meet", "pick"].contains(next.key)
    }

    /// Speech sometimes renders "four thirty" as 430. Only restore the colon
    /// if the speaker is explicitly replacing an already formatted clock time.
    private static func correctedTime(_ word: Word, replacing old: Word) -> Word? {
        guard old.isMeridiem || (old.key.contains(":") && old.value == .number),
              (3...4).contains(word.key.count),
              word.key.allSatisfy(\.isNumber), let hour = Int(word.key.dropLast(2)), hour < 24,
              let minutes = Int(word.key.suffix(2)), minutes < 60 else { return nil }
        return Word(word.key.dropLast(2) + ":" + word.text.dropFirst(word.key.count - 2))
    }

    /// A time or quantity can span several words. A pause delimits the value,
    /// even when the next sentence also begins with a number.
    private static func leadingValue(in words: ArraySlice<Word>) -> ArraySlice<Word> {
        guard words.first?.value == .number else { return words.prefix(1) }
        var end = words.startIndex + 1
        while end < words.endIndex, !words[end - 1].paused, words[end].value == .number {
            end += 1
        }
        return words[..<end]
    }

    /// A weak cue can introduce a new statement. Only consume a replacement
    /// if the entire fragment aligns, including repeated units or a time
    /// qualifier. An unknown continuation could be a predicate ("looks better").
    private static func isReplacementFragment(
        _ words: ArraySlice<Word>, replacing old: ArraySlice<Word>, allowUnit: Bool
    ) -> Bool {
        guard let first = words.first, let previous = old.first else { return false }
        var remaining = words
        var original = old
        if anchors.contains(first.key) && first.key == previous.key {
            remaining = remaining.dropFirst()
            original = original.dropFirst()
        }
        guard let head = remaining.first else { return false }
        let value = leadingValue(in: remaining)
        if value.last?.paused == true { return true }
        remaining = remaining[value.endIndex...]
        original = original.dropFirst()

        // Consume a last name or a repeated unit ("John Smith" / "Jane Doe",
        // "three tickets" / "four tickets") before checking the rest.
        while let word = remaining.first, let oldWord = original.first,
              word.key == oldWord.key || (head.isName && word.isName && oldWord.isName) {
            if word.paused { return true }
            remaining = remaining.dropFirst()
            original = original.dropFirst()
        }
        if let next = remaining.first,
           next.isMeridiem || (head.isName && head.value == nil && next.isName) ||
            (allowUnit && head.value == .number && next.key.hasSuffix("s")) {
            if next.paused { return true }
            remaining = remaining.dropFirst()
        }
        if let next = remaining.first, ["at", "on", "by", "for", "this", "next"].contains(next.key) {
            guard let time = remaining.dropFirst().first, time.value == .day || time.value == .number else { return false }
            remaining = remaining.dropFirst()
        }
        while let word = remaining.first {
            if let edit = cue(in: remaining), remaining.dropFirst(edit.length).first?.value == head.value,
               head.value != nil { return true }
            if head.value == .day && word.beginsThought { return true }
            // A following request belongs to the next sentence.
            let followup = remaining.drop(while: { $0.key == "oh" || $0.key == "and" })
            if let auxiliary = followup.first, ["can", "could", "will", "would"].contains(auxiliary.key) {
                return ["you", "we"].contains(followup.dropFirst().first?.key ?? "")
            }
            guard word.value == .day || word.value == .number || word.isMeridiem ||
                ["instead", "please", "tonight", "morning", "afternoon", "evening"].contains(word.key)
            else {
                // Mid-phrase day repair right after a comma ("missing Tuesday, sorry Wednesday afternoon physical therapy")
                // continues with a noun phrase rather than starting a new predicate clause ("Wednesday looks better").
                if head.value == .day, allowUnit,
                   !["is", "was", "are", "were", "has", "had", "looks", "seems", "works", "suits", "left",
                     "arrived", "came", "went", "will", "can", "could", "should", "would", "already", "and"].contains(word.key) {
                    return true
                }
                return false
            }
            if word.paused { return true }
            remaining = remaining.dropFirst()
        }
        return true
    }

    /// Prefer a matching unit over mere proximity. In "5% for two
    /// months, correction 10%" the duration is a separate quantity.
    private static func matchingValue(in clause: ArraySlice<Word>, for after: ArraySlice<Word>) -> Int? {
        guard let first = after.first, let kind = first.value else { return nil }
        if kind == .number {
            if let marker = first.numericMarker,
               let index = clause.lastIndex(where: { $0.value == .number && $0.numericMarker == marker }) {
                return index
            }
            let number = leadingValue(in: after)
            if number.last?.paused == false, let unit = after[number.endIndex...].first,
               !anchors.contains(unit.key),
               let match = clause.indices.dropLast().last(where: { i in
                   clause[i].value == .number && clause[i + 1].key == unit.key
               }) {
                return match
            }
        }
        return clause.suffix(7).lastIndex { $0.value == kind }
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
        let repeatsStart = clause.count > 1 && next != nil &&
            clause.prefix(2).elementsEqual(after.prefix(2), by: { $0.key == $1.key })
        let restart = restarts.contains(first.key) && next != nil
        let anchor = anchors.contains(first.key) ? clause.suffix(6).lastIndex { $0.key == first.key } : nil
        let value = matchingValue(in: clause, for: after)
        let names = first.isName && last.isName && clause.count > 1
        let nameStart = names && clause.count > 2 && clause[end - 2].isName && next?.isName == true
            ? end - 2 : end - 1

        if marker.key == "i" {
            if ["it", "that", "to", "what", "this", "well", "every"].contains(first.key) || last.key == "what" { return nil }
            if !paused && !repeatsStart && restart { return nil }
        }
        if !last.paused && ["i'm", "am", "so", "feel", "said", "say", "says", "saying",
                            "is", "it's", "there's", "that's", "have", "has", "was", "are", "were"].contains(last.key) {
            return nil
        }
        if words.last?.key == "no" && first.key == "longer" { return nil }
        // Capitalization alone cannot make an unmatched day, color or
        // quantity interchangeable with the recipient of a message.
        if (first.value != nil || last.value != nil) && value == nil && !restart && anchor == nil && !repeatsStart {
            return nil
        }
        if cue == .ambiguous || cue == .chained {
            // "Red paint but no blue paint" is a coordinated exclusion, even
            // though both sides contain a color and share the same noun.
            if marker.key == "no" && clause.suffix(2).contains(where: { ["and", "but", "or", "yet", "with"].contains($0.key) }) {
                return nil
            }
            if cue == .ambiguous && marker.key == "wait" && !paused { return nil }
            let changeOfPlan = marker.key == "actually" && first.key == "let's"
            if !changeOfPlan && !repeatsStart && !(cue == .chained && restart) {
                // Combining two hesitant cues does not make a following
                // predicate safe to splice into the preceding sentence.
                if let start = anchor ?? value ?? (names ? nameStart : nil) {
                    let allowUnit = (cue == .chained || marker.key == "sorry" || (marker.key == "no" && first.value == .number))
                        && !DictationSpacing.endsSentence(last.text)
                    guard isReplacementFragment(after, replacing: clause[start...], allowUnit: allowUnit) else { return nil }
                } else if cue == .ambiguous || (next != nil && !first.paused) {
                    return nil
                }
            }
        }

        if let anchor { return anchor..<end }
        if restart || repeatsStart { return clause.startIndex..<end }
        if let value {
            // Keep a shared unit or meridiem unless the replacement repeats it.
            // A code or phone number can span multiple consecutive numeric tokens.
            var start = value
            let correctedNumber = leadingValue(in: after)
            if first.value == .number {
                while start > clause.startIndex, clause[start - 1].value == .number, !clause[start - 1].paused {
                    start -= 1
                }
            }
            if last.isMeridiem && value == end - 2 {
                let hasMeridiem = correctedNumber.last?.paused == false &&
                    after[correctedNumber.endIndex...].first?.isMeridiem == true
                return hasMeridiem ? start..<end : start..<(value + 1)
            }
            let following = after[correctedNumber.endIndex...].first
            if value == end - 1 { return start..<end }
            if first.value == .day && last.isDayPart && value == end - 2 {
                return following?.isDayPart == true ? start..<end : start..<(value + 1)
            }
            if following == nil || correctedNumber.last?.paused == true || following?.key == clause[value + 1].key {
                return start..<(value + 1)
            }
            // "three oranges, actually four bananas" has no matching unit.
            return nil
        }
        if names { return nameStart..<end }
        // A bare "I mean" can be literal ("I think I mean business"). Require
        // a marked object slot for an otherwise untyped one-word correction.
        if marker.key == "i" {
            guard last.text.hasSuffix(","), next == nil, clause.count >= 2,
                  ["want", "order", "get", "bring", "buy", "need", "prefer"].contains(clause[end - 2].key)
            else { return nil }
        }
        if marker.key == "make" || marker.key == "correction" || (cue != .repair && cue != .chained) { return nil }
        // Allow an explicit short edit such as "order coffee, I mean tea". Don't
        // splice an unrelated sentence onto the final word.
        guard next == nil || first.paused || (paused && after.count <= 3) else { return nil }
        return (end - 1)..<end
    }
}
