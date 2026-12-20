import Foundation

extension DictationRepairs {
    /// Both ranges belong to this utterance. An edit can never delete text
    /// that was already in the host document, or reach across a quote or line.
    struct Edit {
        let target: Range<Int>
        let replacement: ArraySlice<Word>
        let next: Int

        func apply(to words: inout [Word]) {
            let oldEnding = words[words.count - 1].trailingMarks
            let originalStop = oldEnding.filter { ".!?…".contains($0) }
            let newStop = replacement.last?.trailingMarks.filter { ".!?…".contains($0) } ?? ""
            let stop = originalStop.isEmpty ? newStop : originalStop
            let middle = target.upperBound < words.endIndex
            var inserted = Array(replacement)
            if let last = inserted.last {
                let marks = middle ? words[target.upperBound - 1].trailingMarks : stop
                inserted[inserted.count - 1] = Word(last.withoutMarks + marks)
            }
            words.replaceSubrange(target, with: inserted)
            if (middle || inserted.isEmpty), let tail = words.last, !DictationSpacing.endsSentence(tail.text) {
                words[words.count - 1] = Word(tail.withoutMarks + stop)
            }
        }
    }

    /// "Change OLD to NEW" and "replace OLD with NEW" require one complete,
    /// unambiguous occurrence of OLD in the current thought.
    static func spokenEdit(in input: ArraySlice<Word>, previous: [Word]) -> Edit? {
        guard let last = previous.last else { return nil }
        let intro = input.prefix(3).prefix { ["actually", "no", "wait", "sorry"].contains($0.key) }
        let commandWords = input.dropFirst(intro.count)
        guard let verb = commandWords.first?.key,
              ["change", "replace", "delete", "remove", "ignore", "scratch", "strike"].contains(verb)
        else { return nil }
        let clause = lastClause(in: previous)
        guard !isLiteralVerb(in: clause),
              last.paused || !["and", "but", "or", "then", "that", "if", "when", "also"].contains(last.key)
        else { return nil }
        let command = commandPhrase(in: commandWords)
        guard let end = command.last else { return nil }
        if end.text.hasSuffix("?") {
            // Speech can put the question mark after a correction. Require
            // an existing question with an explicit target in that case.
            guard verb == "change" || verb == "replace", !last.paused,
                  let opener = clause.first, ["can", "could", "would", "will", "did", "do", "should"].contains(opener.key)
            else { return nil }
        }

        if verb == "change" || verb == "replace" {
            let delimiter = verb == "change" ? "to" : "with"
            guard let split = command.firstIndex(where: { $0.key == delimiter }) else { return nil }
            let old = command[(command.startIndex + 1)..<split]
            let new = command[(split + 1)...]
            guard let target = uniqueMatch(old, in: clause), isShortReplacement(new) else { return nil }
            if !last.paused && target.upperBound < clause.endIndex {
                // Without a pause, look for corroborating structure. A list,
                // a date or a pair of names can locate the intended item.
                let tail = clause[target.upperBound...]
                let list = tail.count == 2 && tail.first?.key == "and"
                let time = tail.count == 1 && (last.value == .day || ["tonight", "later"].contains(last.key))
                let names = old.first?.isName == true && new.first?.isName == true
                let sameKind = old.first?.value != nil && old.first?.value == new.first?.value
                guard list || time || names || sameKind else { return nil }
            }
            return Edit(target: target, replacement: new, next: command.endIndex)
        }

        // Only a complete editing command can remove words. A longer request
        // such as "delete the last word from the title" is dictated literally.
        let keys = command.dropFirst().map(\.key)
        guard let article = keys.first, ["that", "the", "my"].contains(article),
              keys.count >= 3, keys[1] == "last", last.paused || clause.count >= 3 else { return nil }
        // Speech can omit a sentence boundary. A trailing deletion must
        // never empty the entire recording when nothing would remain to undo.
        let canRemoveClause = clause.startIndex > 0 || command.endIndex < input.endIndex
        if keys.count == 3, keys[2] == "sentence" {
            guard canRemoveClause else { return nil }
            return Edit(target: clause.indices, replacement: [], next: command.endIndex)
        }
        let count: Int
        if keys.count == 3, keys[2] == "word" {
            count = 1
        } else if keys.count == 4, keys[3] == "words",
                  let amount = Int(keys[2]) ?? cardinalWords.firstIndex(of: keys[2]) {
            count = amount
        } else {
            return nil
        }
        guard count > 0, count <= clause.count, count < clause.count || canRemoveClause else { return nil }
        return Edit(target: clause.suffix(count).indices, replacement: [], next: command.endIndex)
    }

    /// Speech sometimes omits the pause in "change A to B replace B
    /// with C". Split only when the second command names the first result.
    private static func commandPhrase(in words: ArraySlice<Word>) -> ArraySlice<Word> {
        let phrase = firstPhrase(in: words, limit: 10)
        guard let last = phrase.last else { return phrase }
        if let verb = phrase.first?.key, verb == "change" || verb == "replace",
           let delimiter = phrase.firstIndex(where: { $0.key == (verb == "change" ? "to" : "with") }) {
            let replacement = phrase[(delimiter + 1)...]
            for i in replacement.indices.dropFirst() where ["change", "replace"].contains(words[i].key) {
                let value = words[(delimiter + 1)..<i]
                let next = words[(i + 1)...]
                let connector = words[i].key == "change" ? "to" : "with"
                if next.count > value.count + 1, next.dropFirst(value.count).first?.key == connector,
                   next.prefix(value.count).elementsEqual(value, by: { $0.key == $1.key }) {
                    return phrase[..<i]
                }
            }
        }
        return DictationSpacing.endsSentence(last.text) || phrase.endIndex == words.endIndex ? phrase : []
    }

    private static let cardinalWords = [
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"
    ]

    /// Bound the parser's lookahead so a cue cannot swallow the next sentence.
    private static func firstPhrase(in input: ArraySlice<Word>, limit: Int) -> ArraySlice<Word> {
        let head = input.prefix(limit)
        if let end = head.firstIndex(where: \.paused) { return head[...end] }
        return head
    }

    private static func isShortReplacement(_ words: ArraySlice<Word>) -> Bool {
        guard (1...4).contains(words.count) else { return false }
        return !words.contains { word in
            ["if", "unless", "because", "when", "until", "and", "but", "or", "please"].contains(word.key)
                || (words.count > 1 && ["i", "we", "you", "they", "can", "should", "would"].contains(word.key))
        }
    }

    private static func uniqueMatch(_ phrase: ArraySlice<Word>, in clause: ArraySlice<Word>) -> Range<Int>? {
        guard (1...4).contains(phrase.count), phrase.count <= clause.count else { return nil }
        return uniqueSpan(in: clause, count: phrase.count) { candidate in
            candidate.elementsEqual(phrase) { left, right in
                let literal = DictationSpacing.isLiteralToken(left.text) || DictationSpacing.isLiteralToken(right.text)
                if literal { return left.withoutMarks == right.withoutMarks }
                return left.withoutMarks.caseInsensitiveCompare(right.withoutMarks) == .orderedSame
            }
        }
    }

    /// Prefer evidence about both sides of the edit over a guess at the
    /// final word. "I meant Lee, not Pat" names the target explicitly.
    static func targetedEdit(
        in clause: ArraySlice<Word>, after: ArraySlice<Word>, explicit: Bool
    ) -> Edit? {
        guard !after.isEmpty, !clause.isEmpty else { return nil }
        if explicit, let contrast = contrastiveEdit(in: clause, after: after) { return contrast }

        let phrase = firstPhrase(in: after, limit: 6)
        guard let last = phrase.last, last.paused || phrase.endIndex == after.endIndex,
              let first = phrase.first, first.key != "i", !first.key.isEmpty else { return nil }

        // "The green folder" can point back past another article in "the
        // blue folder by the door". Require agreement on the head noun.
        if phrase.count >= 2, let range = alignedPhrase(phrase, in: clause) {
            return Edit(target: range, replacement: phrase, next: phrase.endIndex)
        }

        if phrase.count == 2, isDate(phrase), let range = uniqueSpan(in: clause, count: 2, matching: isDate) {
            return Edit(target: range, replacement: phrase, next: phrase.endIndex)
        }

        if explicit, phrase.count <= 4, phrase.allSatisfy(\.isName), let range = uniqueName(in: clause) {
            return Edit(target: range, replacement: phrase, next: phrase.endIndex)
        }

        // Keep the unit with the quantity, even when its inflection
        // changes ("two seats for Lee, make that one seat").
        if explicit, let target = quantityTarget(for: phrase, in: clause) {
            return Edit(target: target, replacement: phrase, next: phrase.endIndex)
        }

        // A bare numeral can inherit the sign of the amount it corrects.
        if phrase.count == 1, first.key.first?.isNumber == true, first.numericMarker == nil,
           let old = clause.last, let marker = old.numericMarker, marker != ":" {
            let number = first.withoutMarks
            let amount = marker == "%" ? number + "%" : String(marker) + number
            return Edit(target: clause.suffix(1).indices, replacement: [Word(amount + first.trailingMarks)],
                        next: phrase.endIndex)
        }

        return nil
    }

    private static func contrastiveEdit(in clause: ArraySlice<Word>, after: ArraySlice<Word>) -> Edit? {
        let sentence = after.prefix(10).prefix { !DictationSpacing.endsSentence($0.text) }
        guard let index = sentence.firstIndex(where: { $0.key == "not" || $0.key == "instead" }),
              index > after.startIndex else { return nil }
        let replacement = after[..<index]
        let instead = after[index].key == "instead"
        if instead && after[(index + 1)...].first?.key != "of" { return nil }
        let old = firstPhrase(in: after[(index + (instead ? 2 : 1))...], limit: 4)
        guard let last = old.last, last.paused || old.endIndex == after.endIndex,
              let target = uniqueMatch(old, in: clause), isShortReplacement(replacement) else { return nil }
        return Edit(target: target, replacement: replacement, next: old.endIndex)
    }

    static func uniqueName(in clause: ArraySlice<Word>) -> Range<Int>? {
        // Initial capitalization alone is not evidence of a name. Skip the
        // first word and require one contiguous run, never guess among people.
        var match: Range<Int>?
        for i in clause.indices.dropFirst() where clause[i].isName {
            if let prior = match {
                guard prior.upperBound == i, !clause[i - 1].paused else { return nil }
                match = prior.lowerBound..<(i + 1)
            } else {
                match = i..<(i + 1)
            }
        }
        return match
    }

    private static func quantityTarget(for phrase: ArraySlice<Word>, in clause: ArraySlice<Word>) -> Range<Int>? {
        func unit(_ word: String) -> String {
            if word == "people" { return "person" }
            return word.hasSuffix("s") ? String(word.dropLast()) : word
        }
        func amount(_ word: Word) -> Bool { word.value == .number || ["a", "an"].contains(word.key) }

        guard phrase.count >= 2, let last = phrase.last, last.value == nil,
              phrase.dropLast().allSatisfy(amount) else { return nil }
        let durations = ["second", "minute", "hour", "day", "week", "month", "year"]
        let requested = unit(last.key)
        var target: Range<Int>?
        for i in clause.indices.dropFirst() {
            let current = unit(clause[i].key)
            guard current == requested || (durations.contains(current) && durations.contains(requested)),
                  amount(clause[i - 1]), !clause[i - 1].paused else { continue }
            guard target == nil else { return nil }
            var start = i - 1
            while start > clause.startIndex && clause[start - 1].value == .number && !clause[start - 1].paused {
                start -= 1
            }
            target = start..<(i + 1)
        }
        return target
    }

    private static func isDate(_ words: ArraySlice<Word>) -> Bool {
        guard let month = words.first, let last = words.last, let day = Int(last.key),
              (1...31).contains(day) else { return false }
        return ["january", "february", "march", "april", "may", "june", "july",
                "august", "september", "october", "november", "december"].contains(month.key)
    }

    private static func alignedPhrase(_ phrase: ArraySlice<Word>, in clause: ArraySlice<Word>) -> Range<Int>? {
        guard let first = phrase.first, let last = phrase.last else { return nil }
        let reference = first.text.count >= 2 && first.text.allSatisfy(\.isUppercase)
        guard reference || ["the", "a", "an", "my", "our", "on", "in", "at", "to", "for", "with"].contains(first.key)
        else { return nil }
        return uniqueSpan(in: clause, count: phrase.count) { candidate in
            let articles = ["a", "an", "the"]
            let matchingArticle = articles.contains(first.key) && articles.contains(candidate.first?.key ?? "")
            guard candidate.first?.key == first.key || matchingArticle else { return false }
            if reference && phrase.count == 2 {
                return candidate.last?.value == .number && last.value == .number
            }
            guard phrase.count >= 3, candidate.last?.key == last.key else { return false }
            return zip(candidate.dropFirst(), phrase.dropFirst()).filter { $0.key != $1.key }.count == 1
        }
    }

    private static func uniqueSpan(
        in clause: ArraySlice<Word>, count: Int, matching: (ArraySlice<Word>) -> Bool
    ) -> Range<Int>? {
        var match: Range<Int>?
        for start in clause.indices where start + count <= clause.endIndex {
            let range = start..<(start + count)
            if matching(clause[range]) {
                guard match == nil else { return nil }
                match = range
            }
        }
        return match
    }
}
