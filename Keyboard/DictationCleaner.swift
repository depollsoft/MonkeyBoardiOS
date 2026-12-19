import Foundation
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
enum RuleBasedDictationCleaner {
    private static let intentionalDoubles: Set<String> = [
        "very", "really", "so", "too", "much", "more", "ha", "no", "yes", "bye", "far", "long", "many"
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
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        text = applySpokenBreaks(text)
        text = normalizeSpacingAndPunctuation(text)
        text = fixPronounI(text)
        if sentenceStart {
            text = capitalizeSentenceStarts(text)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func cleanSmart(_ input: String, sentenceStart: Bool = true) -> String {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        text = applySpokenBreaks(text)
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
        text = addTerminalPunctuationIfNeeded(text)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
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
        text = replaceRegex(text, pattern: #"(?i)\s*\bnew paragraph\b\s*"#, with: "\n\n")
        text = replaceRegex(text, pattern: #"(?i)\s*\bnew line\b\s*"#, with: "\n")
        return text
    }

    /// Handles "scratch that" / "never mind" / "forget that" / "start over":
    /// drops the aborted current sentence while preserving earlier completed sentences.
    private static func resolveFullResets(_ input: String) -> String {
        let cues = #"(?i)\b(?:scratch that|never\s?mind|forget that|start over)\b"#
        guard let regex = try? NSRegularExpression(pattern: cues) else { return input }

        var text = input
        for _ in 0..<4 {
            let ns = text as NSString
            guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else {
                break
            }
            let before = ns.substring(to: match.range.location)
            let after = ns.substring(from: match.range.location + match.range.length)
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",.:;—–-")))

            // Preserve any completed sentences before the aborted fragment.
            let preservedPrefix: String
            if let lastEnd = before.lastIndex(where: { ".!?\n".contains($0) }) {
                preservedPrefix = String(before[...lastEnd]).trimmingCharacters(in: .whitespaces)
            } else {
                preservedPrefix = ""
            }

            if after.isEmpty {
                // If user only said "... scratch that" at the end with nothing after, drop the aborted sentence.
                text = preservedPrefix.isEmpty ? "" : preservedPrefix
            } else if preservedPrefix.isEmpty {
                text = after
            } else {
                let joiner = preservedPrefix.hasSuffix("\n") ? "" : " "
                text = preservedPrefix + joiner + after
            }
        }
        return text
    }

    /// Removes standalone vocal hesitations (um, uh, erm, hmm, etc.) without touching real words.
    private static func removePureFillers(_ input: String) -> String {
        var text = input
        let fillerPattern = #"(?i)(?:^|(?<=[\s,;:—–\-(]))(?:u+m+h*|u+h+m*|e+r+m*|h+m+m*|m+h+m+|uh-huh|mm-hmm)(?:(?=$|[\s,.;:!?—–\-)]))[,;]?"#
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
    /// - "send it to John, wait no, Sarah" -> "send it to Sarah"
    /// - "let's get pizza, sorry I mean sushi" -> "let's get sushi"
    /// - "let's go to the park, actually no, let's stay home" -> "let's stay home"
    private static func resolveInlineCorrections(_ input: String) -> String {
        let cuePattern = #"(?i)[\s,;:—–\-]+\b(?:actually\s+no|no\s+wait|wait\s+no|actually\s+wait|sorry\s+no|sorry\s+i\s+meant|sorry\s+i\s+mean|i\s+meant|actually\s+make\s+(?:it|that)|make\s+(?:it|that)|or\s+rather)\b[\s,;:—–\-]+"#
        guard let regex = try? NSRegularExpression(pattern: cuePattern) else { return input }

        var text = input
        for _ in 0..<4 {
            let ns = text as NSString
            guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else {
                break
            }
            let before = ns.substring(to: match.range.location)
            let after = ns.substring(from: match.range.location + match.range.length)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !after.isEmpty else {
                text = before
                continue
            }

            // Split `before` into preserved completed sentences + current sentence fragment.
            let preservedPrefix: String
            let currentClause: String
            if let lastEnd = before.lastIndex(where: { ".!?\n".contains($0) }) {
                preservedPrefix = String(before[...lastEnd]).trimmingCharacters(in: .whitespaces)
                currentClause = String(before[before.index(after: lastEnd)...]).trimmingCharacters(in: .whitespaces)
            } else {
                preservedPrefix = ""
                currentClause = before.trimmingCharacters(in: .whitespaces)
            }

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
            } else {
                // Phrase or single-slot replacement.
                // Check if the replacement repeats a leading preposition/article present near the end of `beforeTokens`
                // (e.g. "meet at 3" + "at 4" -> "meet at 4", "go to the park" + "the beach" -> "go to the beach").
                if prepositionsAndArticles.contains(firstAfterLower),
                   let matchIdx = beforeTokens.lastIndex(where: {
                       $0.lowercased().trimmingCharacters(in: .punctuationCharacters) == firstAfterLower
                   }),
                   beforeTokens.count - matchIdx <= 4 {
                    let kept = beforeTokens[..<matchIdx].joined(separator: " ")
                    rebuiltClause = kept.isEmpty ? after : "\(kept) \(after)"
                } else {
                    // Replace the trailing word(s) matching the replacement phrase length (up to 2 words).
                    let replacementSpan = min(beforeTokens.count, replacementTokenCount(in: afterTokens))
                    let kept = beforeTokens.dropLast(replacementSpan).joined(separator: " ")
                    rebuiltClause = kept.isEmpty ? after : "\(kept) \(after)"
                }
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

    private static func replacementTokenCount(in afterTokens: [String]) -> Int {
        // Count tokens up to the first punctuation/conjunction boundary, capped at 2 for safe slot replacement.
        let boundaries: Set<String> = ["and", "or", "but", "because", "so", "then", "if", "when", "that", "which"]
        var count = 0
        for token in afterTokens {
            let clean = token.lowercased().trimmingCharacters(in: .punctuationCharacters)
            if count > 0 && boundaries.contains(clean) { break }
            count += 1
            if token.last.map({ ",.;:!?".contains($0) }) == true { break }
            if count >= 2 { break }
        }
        return max(1, count)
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
                        // Keep the token that preserves trailing punctuation if present.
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
            var s = line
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
            return s.trimmingCharacters(in: .whitespaces)
        }.joined(separator: "\n")
    }

    private static func fixPronounI(_ input: String) -> String {
        var text = input
        text = replaceRegex(text, pattern: #"\bi\b"#, with: "I")
        text = replaceRegex(text, pattern: #"\bi'm\b"#, with: "I'm")
        text = replaceRegex(text, pattern: #"\bi've\b"#, with: "I've")
        text = replaceRegex(text, pattern: #"\bi'll\b"#, with: "I'll")
        text = replaceRegex(text, pattern: #"\bi'd\b"#, with: "I'd")
        return text
    }

    private static func capitalizeSentenceStarts(_ input: String, capitalizeBeginning: Bool = true) -> String {
        var chars = Array(input)
        var shouldCap = capitalizeBeginning
        for i in chars.indices {
            let c = chars[i]
            if shouldCap && c.isLetter {
                if let upper = String(c).uppercased().first {
                    chars[i] = upper
                }
                shouldCap = false
            } else if c == "\n" || ".!?".contains(c) {
                shouldCap = true
            } else if !c.isWhitespace && !"\"'“‘([".contains(c) {
                shouldCap = false
            }
        }
        return String(chars)
    }

    private static func addTerminalPunctuationIfNeeded(_ input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let last = trimmed.last else { return trimmed }
        if ".!?…:;".contains(last) { return trimmed }

        // Extract the final sentence/line to determine whether it is a question.
        let lastSegmentStart = trimmed.lastIndex(where: { ".!?\n".contains($0) })
            .map { trimmed.index(after: $0) } ?? trimmed.startIndex
        let lastSentence = String(trimmed[lastSegmentStart...]).trimmingCharacters(in: .whitespaces)
        let words = lastSentence.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return trimmed }

        if isLikelyQuestion(lastSentence, words: words) {
            return trimmed + "?"
        }
        let totalWords = trimmed.split(whereSeparator: \.isWhitespace)
        if totalWords.count >= 2 {
            return trimmed + "."
        }
        return trimmed
    }

    private static func isLikelyQuestion(_ sentence: String, words: [String]) -> Bool {
        let lower = sentence.lowercased()
        if nonQuestionExclamatives.contains(where: { lower.hasPrefix($0) }) {
            return false
        }
        if let first = words.first?.lowercased().trimmingCharacters(in: .punctuationCharacters),
           questionStarters.contains(first), words.count >= 2 {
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
enum DictationInsertionFormatter {
    private static let preserveMidSentenceCap: Set<String> = [
        "I", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday",
        "January", "February", "March", "April", "May", "June", "July",
        "August", "September", "October", "November", "December"
    ]

    static func format(_ text: String, context: DictationCleanupContext) -> String {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return "" }

        let before = context.beforeCursor ?? ""
        let after = context.afterCursor ?? ""
        let continuingSentence = !context.isSentenceStart && !before.isEmpty

        if continuingSentence {
            value = adjustLeadingCaseForMidSentence(value)
            if after.first?.isLetter == true, value.hasSuffix("."), !value.hasSuffix("...") {
                value.removeLast()
            }
        }

        let needsLeadingSpace: Bool
        if let lastBefore = before.last {
            needsLeadingSpace = !lastBefore.isWhitespace && !"([{\"'“‘/-—".contains(lastBefore)
        } else {
            needsLeadingSpace = false
        }

        let needsTrailingSpace: Bool
        if let firstAfter = after.first {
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
        return firstChar.lowercased() + text.dropFirst()
    }
}
