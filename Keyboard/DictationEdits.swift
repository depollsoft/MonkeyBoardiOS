import Foundation
import NaturalLanguage

extension DictationRepairs {
    /// Both ranges belong to this utterance. An edit can never delete text
    /// that was already in the host document, or reach across a quote or line.
    struct Edit {
        let target: Range<Int>
        let replacement: ArraySlice<Word>
        let next: Int
        var closeAside = false

        func apply(to words: inout [Word], inputEnd: Int) {
            let originalStop = words[words.count - 1].trailingMarks.filter { ".!?…".contains($0) }
            let incoming = replacement.last?.trailingMarks ?? ""
            let newStop = incoming.filter { ".!?…".contains($0) }
            // A pause before "I meant John, who ..." is superseded by the
            // replacement's comma. A contrast ("John, not Bob") consumes it.
            let continues = next < inputEnd && next == replacement.endIndex && [",", ";", ":"].contains(incoming)
            let stop = continues ? incoming : (originalStop.isEmpty ? newStop : originalStop)
            let middle = target.upperBound < words.endIndex
            var inserted = Array(replacement)
            if let first = inserted.first {
                let opening = words[target.lowerBound].text.prefix { "([{".contains($0) }
                let original = words[target.upperBound - 1]
                let closing = String(original.withoutMarks.reversed().prefix { ")]}".contains($0) }.reversed())
                if !opening.isEmpty && !first.text.hasPrefix(opening) {
                    inserted[0] = Word(opening + first.text)
                }
                let last = inserted.count - 1
                var value = inserted[last].withoutMarks
                if !value.hasSuffix(closing) { value += closing }
                let punctuation = closeAside ? "," : (middle ? original.trailingMarks : stop)
                inserted[last] = Word(value + punctuation)
            }
            let closing = inserted.isEmpty ? Self.unmatchedClosers(in: words[target]) : ""
            words.replaceSubrange(target, with: inserted)
            if (middle || inserted.isEmpty), let tail = words.last,
               continues || !closing.isEmpty || !DictationSpacing.endsSentence(tail.text) {
                let retained = tail.withoutMarks + closing
                words[words.count - 1] = Word(retained.hasSuffix(".") && stop == "." ? retained : retained + stop)
            }
        }

        /// A counted deletion can remove the end of an aside. Keep only
        /// the closers whose opening delimiters are in the surviving text.
        private static func unmatchedClosers(in removed: ArraySlice<Word>) -> String {
            var depth = 0
            var closers = ""
            for word in removed {
                for char in word.text {
                    if "([{".contains(char) { depth += 1 }
                    if ")]}".contains(char) {
                        if depth == 0 { closers.append(char) } else { depth -= 1 }
                    }
                }
            }
            return closers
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
            // The connector can itself be part of either phrase. Accept
            // exactly one parse with an unambiguous target in this thought.
            let delimiter = verb == "change" ? "to" : "with"
            var edit: Edit?
            for split in command.indices where command[split].key == delimiter {
                let old = command[(command.startIndex + 1)..<split]
                let new = command[(split + 1)...]
                guard let target = uniqueMatch(old, in: clause), isShortReplacement(new) else { continue }
                guard edit == nil else { return nil }
                edit = Edit(target: target, replacement: new, next: command.endIndex)
            }
            guard let edit, last.paused ||
                    (hasCommandContext(clause) && allowsUnpausedReplacement(edit, in: clause)) else { return nil }
            return edit
        }

        // Only a complete editing command can remove words. A longer request
        // such as "delete the last word from the title" is dictated literally.
        let keys = command.dropFirst().map(\.key)
        // A long prefix alone is not evidence of a pause. In “the editor
        // lets me delete the last word” the command is an ordinary verb.
        let time = last.value == .day || ["tonight", "later", "now"].contains(last.key)
        let unpunctuatedEdit = clause.count >= 4 && hasCommandContext(clause) && (!intro.isEmpty || time)
        guard let article = keys.first, ["that", "the", "my"].contains(article),
              keys.count >= 3, keys[1] == "last", last.paused || unpunctuatedEdit else { return nil }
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
        } else if keys.count == 4, keys[3] == "words" {
            // The punctuation-stripped matching key would turn "-2" into "2".
            let spoken = command[command.startIndex + 3].text.lowercased()
            guard let amount = Int(spoken) ?? cardinalWords.firstIndex(of: spoken) else { return nil }
            count = amount
        } else {
            return nil
        }
        // Explicit word counts can span sentences, but previous contains
        // only the current unquoted line of this recording.
        guard count > 0, count <= previous.count else { return nil }
        let indices = previous.indices.reversed().lazy.filter { !previous[$0].key.isEmpty }.prefix(count)
        guard indices.count == count, let start = indices.last,
              command.endIndex < input.endIndex || previous[..<start].contains(where: { !$0.key.isEmpty }) else { return nil }
        return Edit(target: start..<previous.endIndex, replacement: [], next: command.endIndex)
    }

    /// With no recognized pause, require an identifiable request or plan.
    /// An arbitrary subject can govern “change”, “replace” or “delete”,
    /// even if the words happen to repeat an earlier name or date.
    static func hasCommandContext(_ clause: ArraySlice<Word>) -> Bool {
        guard let first = clause.first, let second = clause.dropFirst().first else { return false }
        let subordinate: Set<String> = [
            "because", "since", "if", "when", "whenever", "whether", "while", "who", "whom", "whose",
            "that", "which", "where", "why", "how", "unless"
        ]
        if clause.contains(where: { subordinate.contains($0.key) }) { return false }
        // A modal or polite opener isn't itself a request to edit. Inspect
        // the main verb, including after "I will" or "can you please".
        let actions: Set<String> = [
            "add", "book", "bring", "buy", "call", "do", "email", "get", "go", "help", "invite", "leave",
            "meet", "need", "order", "pack", "pick", "plan", "put", "reserve", "save", "schedule", "send", "set",
            "take", "tell", "text", "use", "visit", "want", "write"
        ]
        if clause.dropFirst().contains(where: {
            ["watch", "watched", "watching", "hear", "heard", "see", "saw", "observe", "notice",
             "told", "said", "reported", "asked", "explained", "let", "lets"].contains($0.key)
        }) { return false }
        if actions.contains(first.key) { return true }
        var predicate = clause.dropFirst()
        if ["can", "could", "would", "will", "do", "did", "should"].contains(first.key) {
            guard ["we", "you"].contains(second.key) else { return false }
            predicate = predicate.dropFirst()
        } else if ["i", "we"].contains(first.key) {
            if ["can", "will", "should", "would", "could"].contains(second.key) {
                predicate = predicate.dropFirst()
            }
        } else if first.key == "see" && second.key == "you" {
            return true
        } else if !["please", "let's", "i'll", "we'll"].contains(first.key) {
            predicate = []
        }
        if predicate.first?.key == "please" { predicate = predicate.dropFirst() }
        if let firstVerb = predicate.first, ["need", "want"].contains(firstVerb.key),
           predicate.dropFirst().first?.key == "to" {
            predicate = predicate.dropFirst(2)
        }
        if let verb = predicate.first, actions.contains(verb.key) { return true }
        // A scheduled event often ends in “is on Monday” or “is at noon”.
        let ending = clause.suffix(3)
        return ending.first?.key == "is" && ["on", "at", "for"].contains(ending.dropFirst().first?.key ?? "")
            && clause.last?.value != nil
    }

    /// Matching names or colors alone cannot distinguish a command from
    /// narrative speech. Require adjacency, a list or a bounded qualifier
    /// between the matched target and an unpunctuated command.
    private static func allowsUnpausedReplacement(_ edit: Edit, in clause: ArraySlice<Word>) -> Bool {
        var tail = clause[edit.target.upperBound...]
        guard let first = tail.first else { return true }
        if first.key == "and" && tail.count == 2 {
            return clause[edit.target.lowerBound].value == tail.last?.value
        }
        if ["this", "next"].contains(first.key) && tail.count == 2 && tail.last?.value == .day { return true }
        if tail.count == 1 && (first.value == .day || ["tonight", "later"].contains(first.key)) { return true }
        let target = clause[edit.target.lowerBound]
        if target.value == .color || target.value == .size {
            // “Take the red bag to school replace red with black.”
            tail = tail.dropFirst()
            if tail.count == 2 && tail.first?.key == "to" { return true }
        }
        guard let qualifier = tail.first, ["on", "at", "for", "in", "before", "after", "by"].contains(qualifier.key)
        else { return false }
        tail = tail.dropFirst()
        if tail.first?.key == "the" { tail = tail.dropFirst() }
        guard let time = tail.first, tail.count == 1 || (tail.count == 2 && tail.last?.isMeridiem == true) else {
            return false
        }
        return time.value == .day || time.value == .number ||
            ["breakfast", "lunch", "dinner", "work", "school", "morning", "afternoon", "evening"].contains(time.key)
    }

    /// Speech sometimes omits the pause in "change A to B replace B
    /// with C". Split only when the second command names the first result.
    private static func commandPhrase(in words: ArraySlice<Word>) -> ArraySlice<Word> {
        // Two four-word phrases, verb, connector and the next command verb.
        let phrase = firstPhrase(in: words, limit: 11)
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
                let grouping = CharacterSet(charactersIn: "()[]{}")
                let lhs = left.withoutMarks.trimmingCharacters(in: grouping)
                let rhs = right.withoutMarks.trimmingCharacters(in: grouping)
                return !lhs.isEmpty && lhs.caseInsensitiveCompare(rhs) == .orderedSame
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
            if range.upperBound < clause.endIndex && last.trailingMarks == "," && phrase.endIndex < after.endIndex {
                // An appositive follows the corrected name, before the
                // untouched object or deadline. Decline uncertain attachment.
                let aside = firstPhrase(in: after[phrase.endIndex...], limit: 8)
                guard let end = aside.last, end.paused || aside.endIndex == after.endIndex,
                      isNameDescription(aside) else { return nil }
                return Edit(target: range, replacement: after[..<aside.endIndex], next: aside.endIndex, closeAside: true)
            }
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

    /// A determiner can start either "our new lead" or "our team left".
    /// Only move a confirmed noun phrase or a relative clause beside the
    /// corrected name. If tagging is unavailable, keep uncertain text in place.
    private static func isNameDescription(_ words: ArraySlice<Word>) -> Bool {
        guard let first = words.first, words.count >= 2, words.last?.text.hasSuffix("?") == false else { return false }
        if ["who", "whom", "whose"].contains(first.key) { return true }
        guard ["our", "my", "your", "their", "his", "her", "the", "a", "an"].contains(first.key) else { return false }
        let phrase = words.map(\.withoutMarks).joined(separator: " ")
        let prefix = "Email Lee, "
        let text = prefix + phrase + ", the slides."
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = text
        tagger.setLanguage(.english, range: text.startIndex..<text.endIndex)
        let start = text.index(text.startIndex, offsetBy: prefix.count)
        let end = text.index(start, offsetBy: phrase.count)
        let tags = tagger.tags(in: start..<end, unit: .word, scheme: .lexicalClass,
                               options: [.omitPunctuation, .omitWhitespace]).map(\.0)
        return tags.count == words.count && tags.first == .determiner && tags.last == .noun &&
            tags.dropFirst().allSatisfy { $0 == .noun || $0 == .adjective }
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
        // “Lena, our new lead, not Nora” still needs the closing comma
        // before the untouched text following Nora.
        if target.upperBound < clause.endIndex,
           let comma = replacement.firstIndex(where: { $0.trailingMarks == "," }),
           comma + 1 < replacement.endIndex {
            guard isNameDescription(replacement[(comma + 1)...]) else { return nil }
            return Edit(target: target, replacement: replacement, next: old.endIndex, closeAside: true)
        }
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
