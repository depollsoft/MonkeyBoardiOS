import Foundation
import NaturalLanguage
import UIKit
#if canImport(FoundationModels)
import FoundationModels
#endif

enum DictationCleanupMode: String, Codable, Equatable, Sendable {
    /// Google Rambler-style cleanup: removes fillers, resolves self-corrections, adds punctuation.
    case smart
    /// Minimal cleanup: keeps spoken words verbatim with only light spacing/capitalization.
    case verbatim
}

struct DictationCleanupContext: Equatable, Sendable {
    let beforeCursor: String?
    let afterCursor: String?
    let capitalization: UITextAutocapitalizationType

    init(
        beforeCursor: String? = nil,
        afterCursor: String? = nil,
        capitalization: UITextAutocapitalizationType = .sentences
    ) {
        self.beforeCursor = beforeCursor
        self.afterCursor = afterCursor
        self.capitalization = capitalization
    }

    var isSentenceStart: Bool {
        guard capitalization != .none else { return false }
        let line = (beforeCursor ?? "").reversed().prefix { !$0.isNewline }
        let trimmed = line.drop(while: { $0.isWhitespace }).drop(while: { "\"'”’)]".contains($0) })
        guard let end = trimmed.first else { return true }
        return ".!?…".contains(end)
    }
}

struct DictationCleanupResult: Equatable, Sendable {
    let text: String
    let raw: String
    let usedLocalLLM: Bool
}

protocol DictationTextRefining: Sendable {
    var supportsLocalLLM: Bool { get }
    func prewarm()
    func clean(_ raw: String, mode: DictationCleanupMode, context: DictationCleanupContext) async -> DictationCleanupResult
}

/// Cleans spoken transcripts using Apple's on-device FoundationModels when available,
/// with a fast deterministic Rambler fallback that works on every iOS 18+ device.
final class DictationCleaner: DictationTextRefining, @unchecked Sendable {
    static let shared = DictationCleaner()

    #if canImport(FoundationModels)
    private let lock = NSLock()
    private var prewarmedSession: AnyObject?
    #endif

    var supportsLocalLLM: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
            return model.isAvailable
        }
        #endif
        return false
    }

    func prewarm() {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            Task.detached(priority: .utility) { [weak self] in
                guard let self else { return }
                let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
                guard model.isAvailable else { return }
                let session = LanguageModelSession(model: model, instructions: Self.llmInstructions)
                session.prewarm()
                self.lock.withLock {
                    self.prewarmedSession = session
                }
            }
        }
        #endif
    }

    func clean(
        _ raw: String,
        mode: DictationCleanupMode,
        context: DictationCleanupContext = DictationCleanupContext()
    ) async -> DictationCleanupResult {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return DictationCleanupResult(text: "", raw: "", usedLocalLLM: false)
        }
        if mode == .verbatim {
            let formatted = RuleBasedDictationCleaner.cleanVerbatim(trimmed, sentenceStart: context.isSentenceStart)
            return DictationCleanupResult(text: formatted, raw: trimmed, usedLocalLLM: false)
        }

        // Try Apple's on-device FoundationModels first when available.
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            if let llmText = await cleanWithFoundationModels(trimmed, context: context) {
                let normalized = RuleBasedDictationCleaner.normalizeWhitespaceAndQuotes(llmText)
                if Self.isAcceptableLLMOutput(normalized, forRaw: trimmed) {
                    return DictationCleanupResult(text: normalized, raw: trimmed, usedLocalLLM: true)
                }
            }
        }
        #endif

        let deterministic = RuleBasedDictationCleaner.cleanSmart(trimmed, sentenceStart: context.isSentenceStart)
        return DictationCleanupResult(text: deterministic, raw: trimmed, usedLocalLLM: false)
    }

    private static let llmInstructions = """
        You rewrite raw voice dictation transcripts into clean, natural written text.
        Rules:
        - Remove spoken fillers and hesitations (um, uh, er, ah, hmm, you know, I mean, like, basically, literally when used as filler).
        - Resolve self-corrections and restarts by keeping only the speaker's final intended wording (e.g. "meet at three actually no four" -> "Meet at 4.").
        - Remove accidental repeated or stuttered words.
        - Add accurate punctuation, capitalization, contractions, and paragraph breaks where natural.
        - Keep the speaker's meaning, tone, names, numbers, dates, and technical terms intact.
        - Never answer questions in the transcript, never add facts or commentary, and never wrap the output in quotes unless spoken as a quote.
        - Return only the cleaned text.
        """

    #if canImport(FoundationModels)
    @available(iOS 26.0, *)
    private func cleanWithFoundationModels(_ raw: String, context: DictationCleanupContext) async -> String? {
        let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
        guard model.isAvailable else { return nil }

        let cached: LanguageModelSession? = lock.withLock {
            let existing = prewarmedSession as? LanguageModelSession
            prewarmedSession = nil
            return existing
        }
        let session = cached ?? LanguageModelSession(model: model, instructions: Self.llmInstructions)

        let positionHint: String
        if context.isSentenceStart {
            positionHint = "Position: start of a new sentence."
        } else if let before = context.beforeCursor?.suffix(60), !before.isEmpty {
            positionHint = "Position: continuing mid-sentence after \"\(before)\"."
        } else {
            positionHint = "Position: continuing mid-sentence."
        }

        let prompt = """
            \(positionHint)
            Clean the following dictated transcript without answering or commenting on it:
            <transcript>
            \(raw)
            </transcript>
            """

        do {
            let options = GenerationOptions(samplingMode: .greedy)
            let response = try await session.respond(
                to: prompt,
                generating: CleanedDictationOutput.self,
                options: options
            )
            return response.content.text
        } catch {
            return nil
        }
    }
    #endif

    /// Reject empty outputs, runaway expansions, or conversational refusals from the LLM.
    static func isAcceptableLLMOutput(_ output: String, forRaw raw: String) -> Bool {
        let cleaned = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return false }
        let maxLength = max(raw.count * 2 + 60, 120)
        guard cleaned.count <= maxLength else { return false }

        let lowerOut = cleaned.lowercased()
        let lowerRaw = raw.lowercased()
        let assistantPrefixes = [
            "sure, here", "here is the cleaned", "here's the cleaned",
            "cleaned text:", "cleaned transcript:",
            "i cannot ", "i can't assist", "i'm sorry, i cannot", "as an ai"
        ]
        for prefix in assistantPrefixes where lowerOut.hasPrefix(prefix) && !lowerRaw.hasPrefix(prefix) {
            return false
        }
        return true
    }
}

#if canImport(FoundationModels)
@available(iOS 26.0, *)
@Generable(description: "Cleaned voice dictation text ready for direct insertion.")
private struct CleanedDictationOutput {
    @Guide(description: "The cleaned dictation text only, with no preamble, quotes, or explanation.")
    var text: String
}
#endif

/// Deterministic Rambler-style transcript cleaner: removes fillers, resolves common
/// self-corrections, collapses stutters, and restores punctuation and capitalization.
struct RuleBasedDictationCleaner: DictationTextRefining {
    var supportsLocalLLM: Bool { false }
    func prewarm() {}

    func clean(_ raw: String, mode: DictationCleanupMode, context: DictationCleanupContext) async -> DictationCleanupResult {
        let text = mode == .smart
            ? Self.cleanSmart(raw, sentenceStart: context.isSentenceStart)
            : Self.cleanVerbatim(raw, sentenceStart: context.isSentenceStart)
        return DictationCleanupResult(text: text, raw: raw, usedLocalLLM: false)
    }

    private static let intentionalDoubles: Set<String> = [
        "very", "really", "so", "too", "much", "more", "ha", "no", "yes", "bye", "far", "long", "many",
        "had", "is", "that"
    ]

    private static let questionStarters: Set<String> = [
        "who", "what", "where", "when", "why", "how",
        "is", "are", "was", "were", "am",
        "do", "does", "did",
        "can", "could", "would", "will", "should", "shall", "may", "might",
        "have", "has", "had",
        "isn't", "aren't", "wasn't", "weren't",
        "don't", "doesn't", "didn't",
        "can't", "couldn't", "wouldn't", "won't", "shouldn't",
        "haven't", "hasn't", "hadn't"
    ]

    private static let imperativeNonQuestions: [String] = [
        "have a ", "have an ", "have fun", "have some ", "have good ",
        "do it", "do this", "do that", "do me a "
    ]

    private static let questionPronounSubjects: Set<String> = [
        "i", "you", "we", "they", "he", "she", "it", "there"
    ]
    private static let nonQuestionExclamatives: [String] = [
        "what a ", "what an ", "how nice", "how great", "how cool", "how awesome",
        "how funny", "how weird", "how strange", "how good", "how bad", "how sad",
        "how amazing", "how wonderful", "how annoying", "how frustrating"
    ]

    private static let clauseRestartStarters: Set<String> = [
        "i", "i'm", "i'll", "i'd", "i've", "we", "we're", "we'll", "we'd", "we've",
        "let's", "lets", "you", "you're", "they", "they're", "he", "she", "it", "it's",
        "there", "there's", "can", "could", "should", "would", "do", "don't", "please",
        "just", "maybe", "never", "stop", "skip", "cancel", "make", "tell", "ask", "send"
    ]

    private static let prepositionsAndArticles: Set<String> = [
        "at", "on", "in", "to", "for", "with", "from", "by", "about", "into", "of",
        "the", "a", "an", "my", "your", "our", "their", "this", "that"
    ]

    static func cleanVerbatim(_ input: String, sentenceStart: Bool = true) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        var text = applySpokenBreaks(trimmed)
        text = normalizeSpacingAndPunctuation(text)
        text = fixPronounI(text)
        text = capitalizeSentenceStarts(text, capitalizeBeginning: sentenceStart)
        return text.trimmingCharacters(in: .whitespaces)
    }

    static func cleanSmart(_ input: String, sentenceStart: Bool = true) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        var text = applySpokenBreaks(trimmed)
        let hadSpokenBreaks = text.contains("\n")
        text = resolveFullResets(text)
        text = removePureFillers(text)
        text = normalizeSpacingAndPunctuation(text)
        text = removeDiscourseFillers(text)
        text = resolveInlineCorrections(text)
        text = removePureFillers(text)
        text = normalizeSpacingAndPunctuation(text)
        text = removeDiscourseFillers(text)
        text = collapseRepeatedWords(text)
        text = normalizeSpacingAndPunctuation(text)
        text = fixPronounI(text)
        text = capitalizeSentenceStarts(text, capitalizeBeginning: sentenceStart)

        let hasContent = text.contains { $0.isLetter || $0.isNumber }
        if !hasContent {
            return hadSpokenBreaks ? text.trimmingCharacters(in: .whitespaces) : ""
        }

        text = addTerminalPunctuationIfNeeded(text)
        return text.trimmingCharacters(in: .whitespaces)
    }

    static func normalizeWhitespaceAndQuotes(_ input: String) -> String {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip accidental outer double-quotes emitted by an LLM around the entire answer.
        if text.count >= 2, text.hasPrefix("\""), text.hasSuffix("\"") {
            let inner = String(text.dropFirst().dropLast())
            if !inner.contains("\"") { text = inner }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func applySpokenBreaks(_ input: String) -> String {
        var text = input
        text = replaceRegex(text, pattern: #"(?i)[ \t]*\bnew paragraph\b[ \t]*"#, with: "\n\n")
        text = replaceRegex(text, pattern: #"(?i)[ \t]*\bnew line\b[ \t]*"#, with: "\n")
        return text
    }

    /// Finds the last true sentence boundary (`.`, `!`, `?`, or `\n`), ignoring embedded periods
    /// inside decimals (`3.5`) or identifiers (`foo.bar`).
    private static func lastSentenceBoundary(in text: String) -> String.Index? {
        var idx = text.endIndex
        while idx > text.startIndex {
            idx = text.index(before: idx)
            let c = text[idx]
            if c == "\n" || c == "!" || c == "?" {
                return idx
            }
            if c == "." {
                let prevIsAlnum = idx > text.startIndex && {
                    let p = text[text.index(before: idx)]
                    return p.isLetter || p.isNumber
                }()
                let nextIdx = text.index(after: idx)
                let nextIsAlnum = nextIdx < text.endIndex && {
                    let n = text[nextIdx]
                    return n.isLetter || n.isNumber
                }()
                if !(prevIsAlnum && nextIsAlnum) {
                    return idx
                }
            }
        }
        return nil
    }

    /// Splits `before` into `(preservedEarlierSentences, targetClause)` so that if automatic
    /// punctuation placed a `.`/`!`/`?` immediately before a repair/reset cue, we target that
    /// immediately preceding sentence instead of leaving it intact.
    private static func splitForRepair(_ before: String) -> (preserved: String, target: String) {
        let stripped = before.trimmingCharacters(in: .whitespaces)
        guard !stripped.isEmpty else { return ("", "") }

        if let lastEnd = lastSentenceBoundary(in: stripped) {
            let afterLastEnd = String(stripped[stripped.index(after: lastEnd)...])
                .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ",;:—–-")))
            if afterLastEnd.isEmpty {
                // Automatic punctuation ended the immediately preceding sentence right before the cue.
                let withoutEnd = String(stripped[..<lastEnd]).trimmingCharacters(in: .whitespaces)
                if let earlierEnd = lastSentenceBoundary(in: withoutEnd) {
                    let preserved = String(withoutEnd[...earlierEnd]).trimmingCharacters(in: .whitespaces)
                    let target = String(withoutEnd[withoutEnd.index(after: earlierEnd)...]).trimmingCharacters(in: .whitespaces)
                    return (preserved, target)
                }
                return ("", withoutEnd)
            }
            let preserved = String(stripped[...lastEnd]).trimmingCharacters(in: .whitespaces)
            let target = String(stripped[stripped.index(after: lastEnd)...]).trimmingCharacters(in: .whitespaces)
            return (preserved, target)
        }
        return ("", stripped)
    }

    /// Handles "scratch that" / "never mind" / "forget that" / "start over":
    /// drops the aborted current sentence while preserving earlier completed sentences,
    /// skipping negated or grammatical mentions like "Don't start over".
    private static func resolveFullResets(_ input: String) -> String {
        let cues = #"(?i)\b(?:scratch that|never\s?mind|forget that|start over)\b"#
        guard let regex = try? NSRegularExpression(pattern: cues) else { return input }
        let nonRepairPreceders: Set<String> = [
            "don't", "dont", "not", "never", "to", "won't", "wont", "can't", "cant",
            "shouldn't", "shouldnt", "wouldn't", "wouldnt", "didn't", "didnt", "please",
            "will", "would", "could", "should", "must", "might", "may", "let's", "lets"
        ]

        var text = input
        var searchLocation = 0
        for _ in 0..<4 {
            let ns = text as NSString
            guard searchLocation < ns.length,
                  let match = regex.firstMatch(in: text, range: NSRange(location: searchLocation, length: ns.length - searchLocation)) else {
                break
            }
            let before = ns.substring(to: match.range.location)
            let precedingWord = before.split(whereSeparator: \.isWhitespace).last
                .map { String($0).lowercased().trimmingCharacters(in: .punctuationCharacters) } ?? ""
            let endsWithPunctuation = before.trimmingCharacters(in: .whitespaces).last
                .map { ",.;:!?—–-\n".contains($0) } == true
            if !endsWithPunctuation && nonRepairPreceders.contains(precedingWord) {
                searchLocation = match.range.location + match.range.length
                continue
            }

            let after = ns.substring(from: match.range.location + match.range.length)
                .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ",.:;—–-")))

            let (preservedPrefix, _) = splitForRepair(before)

            if after.isEmpty {
                text = preservedPrefix.isEmpty ? "" : preservedPrefix
            } else if preservedPrefix.isEmpty {
                text = after
            } else {
                let joiner = preservedPrefix.hasSuffix("\n") ? "" : " "
                text = preservedPrefix + joiner + after
            }
            searchLocation = 0
        }
        return text
    }

    /// Removes standalone vocal hesitations (um, uh, erm, hmm, etc.) without touching real words
    /// or hyphenated affirmatives like "uh-huh" / "mm-hmm".
    private static func removePureFillers(_ input: String) -> String {
        var text = input
        let fillerPattern = #"(?i)(?:^|(?<=[\s,;:—–(]))(?:u+m+h*|u+h+m*|e+r+m*|h+m+m*|m+h+m+)(?:(?=$|[\s,.;:!?—–)]))[,;]?"#
        text = replaceRegex(text, pattern: fillerPattern, with: "")
        return text
    }

    /// Removes comma-bracketed or clause-leading discourse fillers ("you know,", ", like,", "okay so").
    private static func removeDiscourseFillers(_ input: String) -> String {
        var text = input
        // Mid-sentence comma-bracketed fillers: ", you know," / ", I mean," / ", like," / ", basically," / ", literally,"
        text = replaceRegex(
            text,
            pattern: #"(?i),\s*(?:you know|i mean|like|basically|literally|sort of|kind of)\s*,"#,
            with: " "
        )
        // Trailing ", you know" / ", I mean" before punctuation or end of sentence
        text = replaceRegex(
            text,
            pattern: #"(?i),\s*(?:you know|i mean)\s*(?=[.!?\n]|$)"#,
            with: ""
        )
        // Sentence-leading discourse filler chains ending with a comma ("okay, so basically, ", "um, so, ")
        text = replaceRegex(
            text,
            pattern: #"(?i)(?:^|(?<=[.!?\n]\s))(?:(?:okay|alright|all right|well|so|like|you know|i mean|basically|literally)(?:\s*,\s*|\s+(?=(?:okay|alright|all right|well|so|like|you know|i mean|basically|literally)\b)))+"#,
            with: ""
        )
        // Strip remaining single leading comma-followed discourse starter ("so, " / "well, " / "basically, ")
        text = replaceRegex(
            text,
            pattern: #"(?i)(?:^|(?<=[.!?\n]\s))(?:okay|alright|all right|well|so|like|you know|i mean|basically|literally)\s*,\s*"#,
            with: ""
        )
        // Leading "okay so " / "alright so " when followed by substantive words
        text = replaceRegex(
            text,
            pattern: #"(?i)(?:^|(?<=[.!?\n]\s))(?:okay|alright|all right)\s+so\s+(?=\S)"#,
            with: ""
        )
        return text
    }

    /// Resolves inline self-corrections like:
    /// - "meet at 3, actually no, 4" -> "meet at 4"
    /// - "Let's meet at 3. Actually no, 4 tomorrow" -> "Let's meet at 4 tomorrow"
    /// - "send it to John, wait no, Sarah" -> "send it to Sarah"
    /// - "let's get pizza, sorry I mean sushi" -> "let's get sushi"
    /// - "let's go to the park, actually no, let's stay home" -> "let's stay home"
    private static func resolveInlineCorrections(_ input: String) -> String {
        let cuePattern = #"(?i)[\s.,;:!?—–\-]+\b(?:actually\s+no|no\s+wait|wait\s+no|actually\s+wait|sorry\s+no|sorry\s+i\s+meant|sorry\s+i\s+mean|(?:no|actually|wait)\s+i\s+meant|(?:actually|no|wait)\s+make\s+(?:it|that)|or\s+rather)\b[\s,;:—–\-]+"#
        guard let regex = try? NSRegularExpression(pattern: cuePattern) else { return input }

        var text = input
        for _ in 0..<4 {
            let ns = text as NSString
            guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else {
                break
            }
            let before = ns.substring(to: match.range.location)
            let after = ns.substring(from: match.range.location + match.range.length)
                .trimmingCharacters(in: .whitespaces)
            guard !after.isEmpty else {
                text = before
                continue
            }

            let (preservedPrefix, currentClause) = splitForRepair(before)
            let afterTokens = after.split(whereSeparator: \.isWhitespace).map(String.init)
            let beforeTokens = currentClause.split(whereSeparator: \.isWhitespace).map(String.init)
            guard let firstAfter = afterTokens.first else { break }
            let firstAfterLower = firstAfter.lowercased().trimmingCharacters(in: .punctuationCharacters)

            let rebuiltClause: String
            if beforeTokens.isEmpty {
                rebuiltClause = after
            } else if clauseRestartStarters.contains(firstAfterLower) && afterTokens.count >= 2 {
                // Full clause restart (e.g. "let's go out, actually no, let's stay home").
                rebuiltClause = after
            } else if prepositionsAndArticles.contains(firstAfterLower),
                      let matchIdx = beforeTokens.lastIndex(where: {
                          $0.lowercased().trimmingCharacters(in: .punctuationCharacters) == firstAfterLower
                      }),
                      beforeTokens.count - matchIdx <= 4 {
                // Replacement repeats a leading preposition/article ("go to the park" + "the beach" -> "go to the beach").
                let kept = beforeTokens[..<matchIdx].joined(separator: " ")
                rebuiltClause = kept.isEmpty ? after : "\(kept) \(after)"
            } else {
                // Replace only the final slot token (preserving preceding prepositions/articles like "at" or "to").
                let span = trailingReplacementSpan(beforeTokens: beforeTokens, afterTokens: afterTokens)
                let kept = beforeTokens.dropLast(span).joined(separator: " ")
                rebuiltClause = kept.isEmpty ? after : "\(kept) \(after)"
            }

            if preservedPrefix.isEmpty {
                text = rebuiltClause
            } else {
                let joiner = preservedPrefix.hasSuffix("\n") ? "" : " "
                text = preservedPrefix + joiner + rebuiltClause
            }
        }
        return text
    }

    private static func trailingReplacementSpan(beforeTokens: [String], afterTokens: [String]) -> Int {
        guard beforeTokens.count >= 2 else { return min(1, beforeTokens.count) }
        // Never eat a preposition or article right before the replaced value ("at 3" -> keep "at").
        let penultimate = beforeTokens[beforeTokens.count - 2].lowercased().trimmingCharacters(in: .punctuationCharacters)
        if prepositionsAndArticles.contains(penultimate) {
            return 1
        }
        // Only drop 2 tokens when both before and after end/begin with a clear 2-word time/meridiem pair like "3 pm" -> "4 pm".
        let lastBefore = beforeTokens[beforeTokens.count - 1].lowercased().trimmingCharacters(in: .punctuationCharacters)
        if afterTokens.count >= 2,
           ["am", "pm", "o'clock"].contains(lastBefore),
           ["am", "pm", "o'clock"].contains(afterTokens[1].lowercased().trimmingCharacters(in: .punctuationCharacters)) {
            return 2
        }
        return 1
    }

    /// Collapses immediate 1-word and 2-word stutters ("I I think" -> "I think", "we should we should" -> "we should").
    private static func collapseRepeatedWords(_ input: String) -> String {
        let lines = input.components(separatedBy: "\n")
        return lines.map { line in
            let tokens = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard tokens.count >= 2 else { return line }

            // First collapse single-word stutters.
            var singlePass = [String]()
            for token in tokens {
                if let prev = singlePass.last {
                    let prevNorm = prev.lowercased().trimmingCharacters(in: .punctuationCharacters)
                    let currNorm = token.lowercased().trimmingCharacters(in: .punctuationCharacters)
                    let prevEndsSentence = prev.last.map { ".!?".contains($0) } == true
                    if !prevEndsSentence, !currNorm.isEmpty, prevNorm == currNorm,
                       !intentionalDoubles.contains(currNorm) {
                        if token.last?.isPunctuation == true && prev.last?.isPunctuation != true {
                            singlePass[singlePass.count - 1] = token
                        }
                        continue
                    }
                }
                singlePass.append(token)
            }

            // Next collapse immediate 2-word phrase stutters ("we should we should").
            var out = [String]()
            var i = 0
            while i < singlePass.count {
                if i + 3 < singlePass.count {
                    let a0 = singlePass[i].lowercased().trimmingCharacters(in: .punctuationCharacters)
                    let a1 = singlePass[i + 1].lowercased().trimmingCharacters(in: .punctuationCharacters)
                    let b0 = singlePass[i + 2].lowercased().trimmingCharacters(in: .punctuationCharacters)
                    let b1 = singlePass[i + 3].lowercased().trimmingCharacters(in: .punctuationCharacters)
                    let hasSentenceBreak = singlePass[i + 1].last.map { ".!?".contains($0) } == true
                    if !hasSentenceBreak, !a0.isEmpty, !a1.isEmpty, a0 == b0, a1 == b1 {
                        i += 2
                        continue
                    }
                }
                out.append(singlePass[i])
                i += 1
            }
            return out.joined(separator: " ")
        }.joined(separator: "\n")
    }

    private static func normalizeSpacingAndPunctuation(_ input: String) -> String {
        let paragraphs = input.components(separatedBy: "\n")
        return paragraphs.map { line in
            // Protect URLs/URIs (e.g. https://example.com?name=alice) from punctuation-spacing edits.
            var protected = [String]()
            var s = protectURLs(in: line, storage: &protected)
            s = replaceRegex(s, pattern: #"[ \t]{2,}"#, with: " ")
            s = replaceRegex(s, pattern: #"\s+([,.;:!?])"#, with: "$1")
            s = replaceRegex(s, pattern: #"([,;:!?])([^\s\d"'”’)\]}.,;:!?])"#, with: "$1 $2")
            // Collapse doubled punctuation like ",," or ",." while preserving ellipses "..."
            s = replaceRegex(s, pattern: #",\s*([,.!?])"#, with: "$1")
            s = replaceRegex(s, pattern: #"([!?])\s*,"#, with: "$1")
            s = replaceRegex(s, pattern: #"\.\s*,"#, with: ".")
            // Remove stray leading punctuation left behind by filler removal.
            s = replaceRegex(s, pattern: #"^\s*[,;:]+\s*"#, with: "")
            s = replaceRegex(s, pattern: #"(?<=[.!?]\s)[,;:]+\s*"#, with: "")
            for (index, original) in protected.enumerated() {
                s = s.replacingOccurrences(of: "\u{FFFC}URL\(index)\u{FFFC}", with: original)
            }
            return s.trimmingCharacters(in: .whitespaces)
        }.joined(separator: "\n")
    }

    private static func protectURLs(in line: String, storage: inout [String]) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"(?i)\b[a-z][a-z0-9+.-]*://\S+"#) else {
            return line
        }
        let ns = line as NSString
        let matches = regex.matches(in: line, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return line }
        var result = line
        for match in matches.reversed() {
            let value = (result as NSString).substring(with: match.range)
            let token = "\u{FFFC}URL\(storage.count)\u{FFFC}"
            storage.append(value)
            result = (result as NSString).replacingCharacters(in: match.range, with: token)
        }
        return result
    }

    private static func fixPronounI(_ input: String) -> String {
        var protected = [String]()
        var text = protectURLs(in: input, storage: &protected)
        text = replaceRegex(text, pattern: #"\bi\b"#, with: "I")
        text = replaceRegex(text, pattern: #"\bi'm\b"#, with: "I'm")
        text = replaceRegex(text, pattern: #"\bi've\b"#, with: "I've")
        text = replaceRegex(text, pattern: #"\bi'll\b"#, with: "I'll")
        text = replaceRegex(text, pattern: #"\bi'd\b"#, with: "I'd")
        for (index, original) in protected.enumerated() {
            text = text.replacingOccurrences(of: "\u{FFFC}URL\(index)\u{FFFC}", with: original)
        }
        return text
    }

    private static func capitalizeSentenceStarts(_ input: String, capitalizeBeginning: Bool = true) -> String {
        var chars = Array(input)
        var shouldCap = capitalizeBeginning
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if shouldCap && c.isLetter {
                // Preserve mixed-case technical/brand terms like "iPhone", "iOS", "macOS", "eBay".
                var end = i + 1
                while end < chars.count && (chars[end].isLetter || chars[end].isNumber) {
                    end += 1
                }
                let hasInternalUpper = chars[(i + 1)..<end].contains(where: \.isUppercase)
                if !hasInternalUpper, let upper = String(c).uppercased().first {
                    chars[i] = upper
                }
                shouldCap = false
            } else if c == "\n" {
                shouldCap = true
            } else if ".!?".contains(c) {
                // Only treat `.` as a sentence boundary when followed by whitespace or end-of-text,
                // so embedded periods in identifiers/domains (`foo.bar`, `example.com`) stay intact.
                let nextIndex = i + 1
                if nextIndex >= chars.count || chars[nextIndex].isWhitespace || "\"'”’)]".contains(chars[nextIndex]) {
                    shouldCap = true
                }
            } else if !c.isWhitespace && !"\"'“‘([".contains(c) {
                shouldCap = false
            }
            i += 1
        }
        return String(chars)
    }

    private static func addTerminalPunctuationIfNeeded(_ input: String) -> String {
        // Preserve trailing spoken line breaks while punctuating the last substantive line.
        let trailingNewlines = String(input.reversed().prefix(while: { $0 == "\n" }))
        let body = String(input.dropLast(trailingNewlines.count)).trimmingCharacters(in: .whitespaces)
        guard !body.isEmpty, let last = body.last else { return input }
        if ".!?…:;".contains(last) { return body + trailingNewlines }

        let lastSegmentStart = body.lastIndex(where: { ".!?\n".contains($0) })
            .map { body.index(after: $0) } ?? body.startIndex
        let lastSentence = String(body[lastSegmentStart...]).trimmingCharacters(in: .whitespaces)
        let words = lastSentence.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return body + trailingNewlines }

        if isLikelyQuestion(lastSentence, words: words) {
            return body + "?" + trailingNewlines
        }
        let totalWords = body.split(whereSeparator: \.isWhitespace)
        if totalWords.count >= 2 {
            return body + "." + trailingNewlines
        }
        return body + trailingNewlines
    }

    private static func isLikelyQuestion(_ sentence: String, words: [String]) -> Bool {
        let lower = sentence.lowercased()
        if nonQuestionExclamatives.contains(where: { lower.hasPrefix($0) })
            || imperativeNonQuestions.contains(where: { lower.hasPrefix($0) }) {
            return false
        }
        let first = words.first?.lowercased().trimmingCharacters(in: .punctuationCharacters) ?? ""
        let second = words.dropFirst().first?.lowercased().trimmingCharacters(in: .punctuationCharacters) ?? ""
        // Distinguish negative imperatives ("Don't forget") from negative questions ("Don't you want to come?").
        if (first == "don't" || first == "dont") && !questionPronounSubjects.contains(second) {
            return false
        }
        if first == "do" && second == "not" {
            return false
        }
        if questionStarters.contains(first), words.count >= 2 {
            return true
        }
        let tagSuffixes = [", right", ", isn't it", ", aren't they", ", aren't we", ", don't you", ", doesn't it", ", didn't you", ", won't you", ", can't we"]
        if tagSuffixes.contains(where: { lower.hasSuffix($0) }) {
            return true
        }
        return false
    }

    private static func replaceRegex(_ input: String, pattern: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return input }
        let range = NSRange(input.startIndex..., in: input)
        return regex.stringByReplacingMatches(in: input, range: range, withTemplate: template)
    }
}

/// Adapts cleaned dictation text to the surrounding cursor context (leading/trailing spaces,
/// mid-sentence casing, and trailing period suppression when inserting before existing text).
@MainActor
enum DictationInsertionFormatter {
    private static let preserveMidSentenceCap: Set<String> = [
        "I", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday",
        "January", "February", "March", "April", "May", "June", "July",
        "August", "September", "October", "November", "December"
    ]

    static func format(_ text: String, context: DictationCleanupContext) -> String {
        var value = text.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else { return "" }

        let before = context.beforeCursor ?? ""
        let after = context.afterCursor ?? ""
        let continuingSentence = !context.isSentenceStart && !before.isEmpty
        let nextNonSpaceAfter = after.drop(while: { $0 == " " || $0 == "\t" }).first

        if continuingSentence && !value.hasPrefix("\n") {
            value = adjustLeadingCaseForMidSentence(value)
        }

        if value.hasSuffix("."), !value.hasSuffix("...") {
            let nextIsSentencePunctuation = nextNonSpaceAfter.map { ".,!?;:".contains($0) } == true
            let nextContinuesMidSentence = continuingSentence && nextNonSpaceAfter?.isLowercase == true
            if nextIsSentencePunctuation || nextContinuesMidSentence {
                value.removeLast()
            }
        }

        let needsLeadingSpace: Bool
        if value.hasPrefix("\n") {
            needsLeadingSpace = false
        } else if let lastBefore = before.last {
            needsLeadingSpace = !lastBefore.isWhitespace && !"([{\"'“‘/-—".contains(lastBefore)
        } else {
            needsLeadingSpace = false
        }

        let needsTrailingSpace: Bool
        if value.hasSuffix("\n") {
            needsTrailingSpace = false
        } else if let firstAfter = after.first {
            needsTrailingSpace = !firstAfter.isWhitespace && !".,!?;:)]}\"'”’".contains(firstAfter)
        } else {
            needsTrailingSpace = false
        }

        return (needsLeadingSpace ? " " : "") + value + (needsTrailingSpace ? " " : "")
    }

    private static func adjustLeadingCaseForMidSentence(_ text: String) -> String {
        guard let firstChar = text.first, firstChar.isUppercase else { return text }
        let firstWord = String(text.prefix { $0.isLetter || $0 == "'" || $0 == "’" })
        guard !firstWord.isEmpty else { return text }
        if preserveMidSentenceCap.contains(firstWord) { return text }
        if firstWord.hasPrefix("I'") || firstWord.hasPrefix("I’") { return text }
        // Keep acronyms (API, NASA) and camelCase proper nouns (iPhone, GitHub) untouched.
        if firstWord.dropFirst().contains(where: \.isUppercase) { return text }
        // Preserve proper names (people, places, organizations) recognized by on-device NLTagger.
        if isProperName(firstWord, in: text) { return text }
        return firstChar.lowercased() + text.dropFirst()
    }

    private static let englishSContractions: Set<String> = [
        "let's", "he's", "she's", "it's", "that's", "there's", "here's",
        "what's", "who's", "where's", "when's", "why's", "how's",
        "everyone's", "everything's", "somebody's", "someone's", "nobody's", "nothing's"
    ]

    private static func isEnglishContraction(_ lower: String) -> Bool {
        let normalized = lower.replacingOccurrences(of: "’", with: "'")
        guard normalized.contains("'") else { return false }
        if englishSContractions.contains(normalized) { return true }
        return normalized.hasSuffix("'t") || normalized.hasSuffix("'re")
            || normalized.hasSuffix("'ve") || normalized.hasSuffix("'ll")
            || normalized.hasSuffix("'d") || normalized.hasSuffix("'m")
    }

    private static func isProperName(_ firstWord: String, in text: String) -> Bool {
        // 1. Check UITextChecker: words that are only valid when capitalized (e.g. Sarah, London, Paris)
        // are proper nouns on every iOS device and simulator without needing NER asset downloads.
        let lower = firstWord.lowercased()
        let checker = UITextChecker()
        let lowerRange = NSRange(location: 0, length: (lower as NSString).length)
        let capRange = NSRange(location: 0, length: (firstWord as NSString).length)
        let lowerMisspelled = checker.rangeOfMisspelledWord(
            in: lower, range: lowerRange, startingAt: 0, wrap: false, language: "en_US"
        ).location != NSNotFound
        if lowerMisspelled {
            let capValid = checker.rangeOfMisspelledWord(
                in: firstWord, range: capRange, startingAt: 0, wrap: false, language: "en_US"
            ).location == NSNotFound
            if capValid {
                return true
            }
        }
        // Recognized English contractions (e.g. "let's", "we're", "don't") are not proper nouns;
        // feeding them into NLTagger's "In <X> yesterday." probe splits on the apostrophe and
        // can false-positive ("Let" -> PlaceName) on iOS 27.0/27.1 and macOS 27.
        // Possessive proper names whose base passes lowercase spellcheck (e.g. "Mark's", "Bill's",
        // "Grant's") are NOT contractions and continue to NLTagger below.
        if isEnglishContraction(lower) {
            return false
        }

        // 2. Also consult on-device NLTagger for proper names whose lowercase forms are common words.
        let tagger = NLTagger(tagSchemes: [.nameType])
        for (prefix, subject) in [("I sent it to ", firstWord), ("In ", firstWord), ("Talk to ", text)] {
            let probe = "\(prefix)\(subject) yesterday."
            tagger.string = probe
            tagger.setLanguage(.english, range: probe.startIndex..<probe.endIndex)
            let wordStart = probe.index(probe.startIndex, offsetBy: prefix.count)
            let (tag, _) = tagger.tag(at: wordStart, unit: .word, scheme: .nameType)
            if tag == .personalName || tag == .placeName || tag == .organizationName {
                return true
            }
        }
        return false
    }
}
