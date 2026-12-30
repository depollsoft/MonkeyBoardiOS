import CoreGraphics
import Foundation

// The app, extension and test bundle each ship the same ordered list. Loading it
// once off the touch path also keeps input and gesture data entirely on-device.
private final class SwipeResources: NSObject {}

struct SwipeLexicon: Sendable {
    struct Entry: Sendable {
        let word: String
        let keys: [UInt8]
        let prior: Double
    }

    struct PrefixPrediction: Sendable {
        let letterProbabilities: [Double]
        let endOfWordProbability: Double
        /// False for a name, typo or empty prefix, where a zero `endOfWordProbability` only means "unknown".
        let isKnownPrefix: Bool
        let alphabet: KeyboardAlphabet

        init(letterProbabilities: [Double], endOfWordProbability: Double, isKnownPrefix: Bool = false,
             alphabet: KeyboardAlphabet = KeyboardLanguage.english.alphabet) {
            self.letterProbabilities = letterProbabilities
            self.endOfWordProbability = endOfWordProbability
            self.isKnownPrefix = isKnownPrefix
            self.alphabet = alphabet
        }

        func probability(for letter: Character) -> Double {
            guard let index = alphabet.keyIndex(for: letter),
                  index < letterProbabilities.count else { return 0 }
            return letterProbabilities[index]
        }
    }

    struct CompactEntry: Sendable {
        let wordOffset: UInt32
        let wordLength: UInt8
        let keyCount: UInt8
        let tapCount: UInt16
        let keyOffset: UInt32
        let prior: Float
    }

    private struct CompletionEntry: Sendable {
        let wordOffset: UInt32
        let wordLength: UInt8
        let rank: UInt16
        let letters: UInt64
    }

    private struct PrefixEntry: Sendable {
        let word: String
        var weight: Float
    }

    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var activeLanguage: KeyboardLanguage = .english
        private var loadedLanguage: KeyboardLanguage?
        private var loaded: SwipeLexicon?
        private var restoreToken: UUID?

        var currentLanguage: KeyboardLanguage {
            lock.withLock { activeLanguage }
        }

        func setActiveLanguage(_ language: KeyboardLanguage) {
            lock.withLock {
                activeLanguage = language
                if loadedLanguage != language {
                    loaded = nil
                    loadedLanguage = nil
                    restoreToken = nil
                }
            }
        }

        func lexicon(for language: KeyboardLanguage) -> SwipeLexicon {
            if let cached: SwipeLexicon = lock.withLock({
                (loadedLanguage == language) ? loaded : nil
            }) {
                return cached
            }
            let resource = KeyboardLanguage.resourceURL(
                forResource: language.vocabularyResource,
                withExtension: "txt",
                in: Bundle(for: SwipeResources.self)
            )
            if let resource, let data = try? Data(contentsOf: resource, options: .mappedIfSafe) {
                let lexicon = SwipeLexicon(
                    utf8Data: data,
                    language: language,
                    predictor: EnglishPredictor.load(for: language),
                    swipeModel: SwipeModel.load(for: language)
                )
                lock.withLock {
                    // Only publish when this language is still active; never overwrite activeLanguage.
                    if activeLanguage == language {
                        loaded = lexicon
                        loadedLanguage = language
                        restoreToken = nil
                    }
                }
                return lexicon
            }
            if language == .english { assertionFailure("Missing swipe vocabulary") }
            // Do not cache an empty fallback while an on-demand language pack is not yet ready.
            return SwipeLexicon("", language: language)
        }

        var current: SwipeLexicon {
            let lang = lock.withLock { activeLanguage }
            return lexicon(for: lang)
        }

        var isLoaded: Bool {
            guard lock.try() else { return false }
            defer { lock.unlock() }
            return loaded != nil
        }

        var needsWarmup: Bool {
            guard lock.try() else { return true }
            defer { lock.unlock() }
            return loaded == nil || loadedLanguage != activeLanguage || restoreToken != nil
        }

        func dropPredictor() {
            lock.withLock {
                guard loaded != nil else { return }
                loaded?.predictor = nil
                loaded?.swipeModel = nil
                restoreToken = UUID()
            }
        }

        // Never rebuild the optional models on the next keystroke. Wait
        // for another presentation and ignore a superseded warm-up.
        func warmUp(for language: KeyboardLanguage? = nil) {
            let target = language ?? lock.withLock { activeLanguage }
            _ = lexicon(for: target)
            guard !Task.isCancelled, let token = lock.withLock({ restoreToken }) else { return }
            let predictor = EnglishPredictor.load(for: target)
            let swipeModel = SwipeModel.load(for: target)
            lock.withLock {
                guard !Task.isCancelled, restoreToken == token, loadedLanguage == target else { return }
                loaded?.predictor = predictor
                loaded?.swipeModel = swipeModel
                restoreToken = nil
            }
        }

        func clear() {
            lock.withLock {
                loaded = nil
                loadedLanguage = nil
                restoreToken = nil
            }
        }
    }

    private static let cache = Cache()
    static var activeLanguage: KeyboardLanguage { cache.currentLanguage }
    static func setActiveLanguage(_ language: KeyboardLanguage) {
        cache.setActiveLanguage(language)
        ContextLanguageModel.setActiveLanguage(language)
    }
    static var isLoaded: Bool { cache.isLoaded }
    static var shared: SwipeLexicon { cache.current }
    static func shared(for language: KeyboardLanguage) -> SwipeLexicon { cache.lexicon(for: language) }
    static func clearCache() { cache.clear() }
    static var needsWarmup: Bool { cache.needsWarmup }
    static func warmUp(for language: KeyboardLanguage? = nil) { cache.warmUp(for: language) }
    static func dropPredictor() { cache.dropPredictor() }

    // Broken contraction stems and joined-word typos split out of OpenSubtitles
    // (e.g. "didn't" -> "didn", "of the" -> "ofthe").
    private static let excludedTokens: Set<String> = [
        "didn", "doesn", "couldn", "wouldn", "shouldn", "isn", "aren",
        "wasn", "weren", "hasn", "hadn", "ain", "mustn", "needn", "shan",
        "ofthe", "forthe", "foryou", "ifyou", "thankyou"
    ]

    // Excluded from default prefix suggestions (still allowed when explicitly typed or swiped).
    private static let excludedCompletions: Set<String> = [
        "don", "fuck", "fucks", "fuckin", "fucking", "fucked", "fucker", "fuckers",
        "motherfucker", "motherfuckers", "motherfucking",
        "shit", "shits", "shite", "shitting", "shitty", "shithead", "shithole", "bullshit",
        "bitch", "bitches", "asshole", "assholes", "bastard", "bastards",
        "dick", "dicks", "dickhead", "cunt", "porn", "porno", "pornography",
        "whore", "whores", "slut", "sluts", "slutty"
    ]

    static let canonicalCompletions: [String: String] = [
        "iphone": "iPhone", "iphones": "iPhones",
        "ipad": "iPad", "ipads": "iPads",
        "ios": "iOS", "ipados": "iPadOS", "macos": "macOS",
        "watchos": "watchOS", "tvos": "tvOS", "visionos": "visionOS",
        "github": "GitHub", "wifi": "Wi-Fi",
        "airpods": "AirPods", "macbook": "MacBook",
        "facetime": "FaceTime", "imessage": "iMessage", "icloud": "iCloud",
        "youtube": "YouTube", "linkedin": "LinkedIn",
        "monday": "Monday", "mondays": "Mondays",
        "tuesday": "Tuesday", "tuesdays": "Tuesdays",
        "wednesday": "Wednesday", "wednesdays": "Wednesdays",
        "thursday": "Thursday", "thursdays": "Thursdays",
        "friday": "Friday", "fridays": "Fridays",
        "saturday": "Saturday", "saturdays": "Saturdays",
        "sunday": "Sunday", "sundays": "Sundays",
        "january": "January", "february": "February",
        "april": "April", "june": "June", "july": "July",
        "september": "September", "october": "October",
        "november": "November", "december": "December",
        "christmas": "Christmas", "thanksgiving": "Thanksgiving",
        "halloween": "Halloween", "easter": "Easter",
        // Some iOS dictionaries accept lowercase names such as "david".
        // Keep a small fallback for consistently capitalized, unambiguous
        // names in the training conversations (selection in Words.md).
        "michael": "Michael", "george": "George", "david": "David", "danny": "Danny",
        "alex": "Alex", "jim": "Jim", "richard": "Richard", "robert": "Robert",
        "kevin": "Kevin", "daniel": "Daniel", "dave": "Dave", "larry": "Larry",
        "english": "English", "america": "America",
        "american": "American", "americans": "Americans"
    ]

    let language: KeyboardLanguage
    let alphabet: KeyboardAlphabet
    var alphabetCount: Int { alphabet.count }

    // The original English ranks are shared with the tap and language models.
    // Later ranks have a second set of first/last buckets, only searched by swipes.
    static let englishBaseCount = 46_280

    // Memory-mapped UTF-8 backing data plus flat index tables avoid
    // per-word String and [UInt8] heap allocations in the keyboard extension.
    private let utf8Data: Data
    let entries: [CompactEntry]
    let bucketOffsets: [Int]
    let keyBytes: [UInt8]

    func word(atOffset offset: UInt32, length: UInt8) -> String {
        let start = Int(offset)
        let len = Int(length)
        return utf8Data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                  start + len <= raw.count else { return "" }
            return String(decoding: UnsafeBufferPointer(start: base.advanced(by: start), count: len), as: UTF8.self)
        }
    }

    var buckets: [[Entry]] {
        let totalBuckets = alphabetCount * alphabetCount
        var result = Array(repeating: [Entry](), count: totalBuckets)
        for bucket in 0..<(bucketOffsets.count - 1) {
            let start = bucketOffsets[bucket]
            let end = bucketOffsets[bucket + 1]
            guard start < end else { continue }
            var list = [Entry]()
            list.reserveCapacity(end - start)
            for idx in start..<end {
                let item = entries[idx]
                let keyStart = Int(item.keyOffset)
                let keys = Array(keyBytes[keyStart..<(keyStart + Int(item.keyCount))])
                list.append(Entry(word: word(atOffset: item.wordOffset, length: item.wordLength),
                                  keys: keys, prior: Double(item.prior)))
            }
            result[bucket % totalBuckets].append(contentsOf: list)
        }
        return result
    }

    // Share the most frequent spellings with tap correction and completions. No history
    // from the host text field is stored in the lexicon.
    private(set) var commonWords = [String: Int]()
    // Canonical display forms preserved from the vocabulary (e.g. German nouns, proper nouns).
    private(set) var canonicalForms = [String: String]()
    // Maps diacritic/hamza-folded spellings (e.g. "manana", "cafe", "nao", "uber") to ranked canonical words.
    private(set) var foldedSpellings = [String: [String]]()
    /// Common words with an apostrophe, by the spelling without it: French "la" for "l'a".
    private(set) var apostropheSpellings = [String: [String]]()
    // Both optional models share the lexicon cache so memory pressure
    // can release them without dropping the essential word indexes.
    private(set) var predictor: EnglishPredictor?
    private(set) var swipeModel: SwipeModel?
    // The vocabulary is in frequency order. Words in `commonWords` start before this byte.
    private let rareOffset: UInt32
    private let completionEntries: [CompletionEntry]
    private let completionOffsets: [Int]
    // Only ranks below UInt16.max are eligible for the typo index.
    // Store the postings for the N³ three-letter keys in one array.
    private let typoOffsets: [UInt32]
    private let typoStarts: [UInt16]

    private let prefixEntries: [PrefixEntry]
    private let initialPrediction: PrefixPrediction
    private let bigramPredictions: [PrefixPrediction]

    init(_ text: String, language: KeyboardLanguage = .english) {
        self.init(utf8Data: Data(text.utf8), language: language)
    }

    init(utf8Data data: Data, language: KeyboardLanguage = .english,
         predictor: EnglishPredictor? = nil, swipeModel: SwipeModel? = nil) {
        self.language = language
        let alphabet = language.alphabet
        self.alphabet = alphabet
        let alphaCount = alphabet.count
        self.swipeModel = swipeModel
        self.predictor = predictor
        let isEnglish = language == .english
        let baseCount = isEnglish ? Self.englishBaseCount : Int.max

        // Both passes must agree on eligibility. Extend only the completion
        // index for rarer words in the model, leaving swipe priors unchanged.
        func includeCompletion(_ lower: String, rank: Int) -> Bool {
            rank < baseCount && (rank < 15_000 || (rank < Int(UInt16.max) && predictor?.recognizes(lower) == true))
                && (!isEnglish || !Self.excludedCompletions.contains(lower))
        }
        let bucketCount = alphaCount * alphaCount
        func bucketIndex(_ start: UInt8, _ end: UInt8, rank: Int) -> Int {
            let bucket = Int(start) * alphaCount + Int(end)
            return rank < baseCount ? bucket : bucket + bucketCount
        }
        var bucketCounts = Array(repeating: 0, count: isEnglish ? 2 * bucketCount : bucketCount)
        var completionCounts = Array(repeating: 0, count: alphaCount)
        var typoOffsets = [UInt32](repeating: 0, count: alphaCount * alphaCount * alphaCount + 1)
        var totalEntries = 0
        var totalKeyBytes = 0
        var commonCount = 0
        var prefixRawCount = 0

        @inline(__always)
        func forEachLine(in buffer: UnsafeBufferPointer<UInt8>,
                         _ body: (Int, Int, UnsafeBufferPointer<UInt8>) -> Void) {
            let count = buffer.count
            guard let base = buffer.baseAddress, count > 0 else { return }
            var rank = 0
            var lineStart = 0
            var i = 0
            while i < count {
                if buffer[i] == 0x0A { // '\n'
                    if i > lineStart {
                        body(rank, lineStart, UnsafeBufferPointer(start: base.advanced(by: lineStart), count: i - lineStart))
                        rank += 1
                    }
                    lineStart = i + 1
                }
                i += 1
            }
            if count > lineStart {
                body(rank, lineStart, UnsafeBufferPointer(start: base.advanced(by: lineStart), count: count - lineStart))
            }
        }

        // Pass 1: exact counts so Pass 2 allocates once with zero subarray growth slack.
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var dedupKeys = [UInt8]()
            dedupKeys.reserveCapacity(32)
            forEachLine(in: bytes) { rank, _, slice in
                guard slice.count <= Int(UInt8.max) else { return }
                let rawWord = String(decoding: slice, as: UTF8.self)
                let lowerWord = language.lowercased(rawWord)
                if isEnglish && Self.excludedTokens.contains(lowerWord) { return }
                if rank < 12_000 { commonCount += 1 }
                let keys = isEnglish ? Self.asciiKeyIndices(slice) : alphabet.keyIndices(for: lowerWord)
                if includeCompletion(lowerWord, rank: rank), let firstKey = keys.first {
                    completionCounts[Int(firstKey)] += 1
                    if keys.count > 4 {
                        for key in Self.typoStartKeys(keys, alphaCount: alphaCount) {
                            typoOffsets[key + 1] += 1
                        }
                    }
                }
                if rank < 20_000 && !keys.isEmpty {
                    prefixRawCount += 1
                }
                dedupKeys.removeAll(keepingCapacity: true)
                for k in keys {
                    if dedupKeys.last != k { dedupKeys.append(k) }
                }
                guard dedupKeys.count >= 2, dedupKeys.count <= Int(UInt8.max),
                      let start = dedupKeys.first, let end = dedupKeys.last else { return }
                bucketCounts[bucketIndex(start, end, rank: rank)] += 1
                totalEntries += 1
                totalKeyBytes += dedupKeys.count
                if !isEnglish && keys.count != dedupKeys.count { totalKeyBytes += keys.count }
            }
        }

        var bucketOffsets = Array(repeating: 0, count: bucketCounts.count + 1)
        for i in bucketCounts.indices { bucketOffsets[i + 1] = bucketOffsets[i] + bucketCounts[i] }
        var bucketWriteCursor = bucketOffsets

        var completionOffsets = Array(repeating: 0, count: alphaCount + 1)
        for i in 0..<alphaCount { completionOffsets[i + 1] = completionOffsets[i] + completionCounts[i] }
        var completionWriteCursor = completionOffsets

        let placeholderEntry = CompactEntry(wordOffset: 0, wordLength: 0, keyCount: 0, tapCount: 0, keyOffset: 0, prior: 0)
        var entries = Array(repeating: placeholderEntry, count: totalEntries)
        var keyBytes = [UInt8]()
        keyBytes.reserveCapacity(totalKeyBytes)

        var completionEntries = Array(repeating: CompletionEntry(wordOffset: 0, wordLength: 0, rank: 0, letters: 0),
                                      count: completionOffsets[alphaCount])
        var commonWords = [String: Int](minimumCapacity: commonCount)
        var rareOffset: UInt32 = 0
        var canonicalForms = [String: String]()
        var foldedSpellings = [String: [String]]()
        var apostropheSpellings = [String: [String]]()

        var rawPrefixEntries = [PrefixEntry]()
        rawPrefixEntries.reserveCapacity(prefixRawCount)
        var initialCounts = Array(repeating: 0.0, count: alphaCount)
        var initialTotal = 0.0
        var bigramCounts = Array(repeating: Array(repeating: 0.0, count: alphaCount), count: alphaCount)
        var bigramTotals = Array(repeating: 0.0, count: alphaCount)

        for i in 1..<typoOffsets.count { typoOffsets[i] += typoOffsets[i - 1] }
        var typoWriteCursor = typoOffsets
        var typoStarts = [UInt16](repeating: 0, count: Int(typoOffsets.last!))

        // Pass 2: populate compact flat tables directly.
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var dedupKeys = [UInt8]()
            dedupKeys.reserveCapacity(32)
            forEachLine(in: bytes) { rank, lineStart, slice in
                guard slice.count <= Int(UInt8.max) else { return }
                let rawWord = String(decoding: slice, as: UTF8.self)
                let lowerWord = language.lowercased(rawWord)
                if isEnglish && Self.excludedTokens.contains(lowerWord) { return }
                if rank < 12_000 {
                    commonWords[lowerWord] = rank
                    rareOffset = UInt32(lineStart + slice.count)
                }
                if !isEnglish {
                    if rawWord != lowerWord {
                        canonicalForms[lowerWord] = rawWord
                    }
                    if rank < 12_000 && lowerWord.contains("'") {
                        apostropheSpellings[Self.withoutApostrophes(lowerWord), default: []].append(rawWord)
                    }
                    if rank < 20_000 {
                        let folded = alphabet.fold(lowerWord)
                        if folded != lowerWord && !folded.isEmpty {
                            var list = foldedSpellings[folded] ?? []
                            if list.count < 4 && !list.contains(rawWord) {
                                list.append(rawWord)
                                foldedSpellings[folded] = list
                            }
                        }
                    }
                }
                let keys = isEnglish ? Self.asciiKeyIndices(slice) : alphabet.keyIndices(for: lowerWord)
                if includeCompletion(lowerWord, rank: rank), let firstKey = keys.first {
                    let letterIdx = Int(firstKey)
                    let dst = completionWriteCursor[letterIdx]
                    let mask = isEnglish ? Self.asciiLetterMask(lowerWord) : alphabet.letterMask(lowerWord)
                    completionEntries[dst] = CompletionEntry(wordOffset: UInt32(lineStart),
                                                             wordLength: UInt8(slice.count),
                                                             rank: UInt16(rank),
                                                             letters: mask)
                    completionWriteCursor[letterIdx] = dst + 1
                    if keys.count > 4 {
                        for key in Self.typoStartKeys(keys, alphaCount: alphaCount) {
                            typoStarts[Int(typoWriteCursor[key])] = UInt16(dst)
                            typoWriteCursor[key] += 1
                        }
                    }
                }
                if rank < 20_000 && !keys.isEmpty {
                    let cleanKeyString = String(keys.map { alphabet.keys[Int($0)] })
                    let weight = 1.0 / pow(Double(rank + 20), 0.85)
                    rawPrefixEntries.append(PrefixEntry(word: cleanKeyString, weight: Float(weight)))
                    let first = Int(keys[0])
                    initialCounts[first] += weight
                    initialTotal += weight
                    if keys.count >= 2 {
                        for i in 0..<(keys.count - 1) {
                            let a = Int(keys[i])
                            let b = Int(keys[i + 1])
                            bigramCounts[a][b] += weight
                            bigramTotals[a] += weight
                        }
                    }
                }
                dedupKeys.removeAll(keepingCapacity: true)
                for k in keys {
                    if dedupKeys.last != k { dedupKeys.append(k) }
                }
                guard dedupKeys.count >= 2, dedupKeys.count <= Int(UInt8.max),
                      let start = dedupKeys.first, let end = dedupKeys.last else { return }
                var prior: Double
                if isEnglish {
                    prior = 0.08 * log(Double(rank + 180) / 180.0)
                    let tailStart = dedupKeys.count <= 3 ? 4_500 : 6_000
                    if rank >= tailStart {
                        let tail = log(Double(rank) / Double(tailStart))
                        prior += (dedupKeys.count <= 3 ? 0.42 : 0.18) * tail
                    }
                    // Require a clearer gesture for an uncommon supplemental spelling.
                    if rank >= baseCount { prior += 0.40 }
                } else {
                    // Non-English vocabularies include many rare inflected forms; a steeper
                    // frequency prior and earlier tail ramp keep common words ahead of obscure
                    // neighbors when fast swipes cut sharp corners.
                    prior = 0.13 * log(Double(rank + 150) / 150.0)
                    let tailStart = dedupKeys.count <= 3 ? 2_500 : 3_000
                    if rank >= tailStart {
                        let tail = log(Double(rank) / Double(tailStart))
                        prior += (dedupKeys.count <= 3 ? 0.52 : 0.32) * tail
                    }
                }
                let keyOffset = UInt32(keyBytes.count)
                keyBytes.append(contentsOf: dedupKeys)
                // Taps keep repeats (including ß → ss). Share the swipe path unless it
                // collapsed a run, then store the full tap sequence immediately after it.
                // English already scores taps directly from the vocabulary bytes.
                if !isEnglish && keys.count != dedupKeys.count {
                    keyBytes.append(contentsOf: keys)
                }
                let bucket = bucketIndex(start, end, rank: rank)
                let dst = bucketWriteCursor[bucket]
                entries[dst] = CompactEntry(wordOffset: UInt32(lineStart),
                                            wordLength: UInt8(slice.count),
                                            keyCount: UInt8(dedupKeys.count),
                                            tapCount: UInt16(keys.count),
                                            keyOffset: keyOffset,
                                            prior: Float(prior))
                bucketWriteCursor[bucket] = dst + 1
            }
        }

        // Sort and merge duplicate normalized prefix keys in-place without a 20k dictionary peak.
        rawPrefixEntries.sort { $0.word < $1.word }
        if !rawPrefixEntries.isEmpty {
            var writeIdx = 0
            for readIdx in 1..<rawPrefixEntries.count {
                if rawPrefixEntries[readIdx].word == rawPrefixEntries[writeIdx].word {
                    rawPrefixEntries[writeIdx].weight += rawPrefixEntries[readIdx].weight
                } else {
                    writeIdx += 1
                    if writeIdx != readIdx {
                        rawPrefixEntries[writeIdx] = rawPrefixEntries[readIdx]
                    }
                }
            }
            if writeIdx + 1 < rawPrefixEntries.count {
                rawPrefixEntries.removeSubrange((writeIdx + 1)...)
            }
        }

        self.utf8Data = data
        self.entries = entries
        self.bucketOffsets = bucketOffsets
        self.keyBytes = keyBytes
        self.commonWords = commonWords
        self.rareOffset = rareOffset
        self.canonicalForms = canonicalForms
        self.foldedSpellings = foldedSpellings
        self.apostropheSpellings = apostropheSpellings
        self.completionEntries = completionEntries
        self.completionOffsets = completionOffsets
        self.typoOffsets = typoOffsets
        self.typoStarts = typoStarts
        self.prefixEntries = rawPrefixEntries

        if initialTotal > 0 {
            initialPrediction = PrefixPrediction(
                letterProbabilities: initialCounts.map { $0 / initialTotal },
                endOfWordProbability: 0,
                alphabet: alphabet
            )
        } else {
            initialPrediction = PrefixPrediction(
                letterProbabilities: Array(repeating: 0, count: alphaCount),
                endOfWordProbability: 0,
                alphabet: alphabet
            )
        }
        bigramPredictions = (0..<alphaCount).map { i in
            let total = bigramTotals[i]
            if total > 0 {
                return PrefixPrediction(
                    letterProbabilities: bigramCounts[i].map { $0 / total },
                    endOfWordProbability: 0,
                    alphabet: alphabet
                )
            }
            return PrefixPrediction(
                letterProbabilities: Array(repeating: 0, count: alphaCount),
                endOfWordProbability: 0,
                alphabet: alphabet
            )
        }
    }

    private static func asciiKeyIndices(_ slice: UnsafeBufferPointer<UInt8>) -> [UInt8] {
        var result = [UInt8]()
        result.reserveCapacity(slice.count)
        for byte in slice {
            let lower = byte | 32
            if (97...122).contains(lower) {
                result.append(lower - 97)
            }
        }
        return result
    }

    private static func asciiLetterMask(_ word: String) -> UInt64 {
        var seen: UInt64 = 0, repeats: UInt64 = 0
        for byte in word.utf8 {
            guard (97...122).contains(byte) else { return 0 }
            let bit = UInt64(1) << (byte - 97)
            repeats |= seen & bit
            seen |= bit
        }
        return seen | (repeats << 32)
    }

    /// Predicts next-letter and end-of-word probabilities for the prefix being typed.
    func nextKeyPrediction(for prefix: String) -> PrefixPrediction {
        let keys = alphabet.keyIndices(for: prefix)
        guard !keys.isEmpty else { return initialPrediction }
        let clean = String(keys.map { alphabet.keys[Int($0)] })
        let prefixLength = clean.count

        // Binary search for the first word >= clean.
        var lo = 0
        var hi = prefixEntries.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if prefixEntries[mid].word < clean {
                lo = mid + 1
            } else {
                hi = mid
            }
        }

        let alphaCount = alphabetCount
        var counts = Array(repeating: 0.0, count: alphaCount)
        var endWeight = 0.0
        var total = 0.0
        var index = lo
        while index < prefixEntries.count {
            let entry = prefixEntries[index]
            guard entry.word.hasPrefix(clean) else { break }
            let weight = Double(entry.weight)
            total += weight
            if entry.word.count == prefixLength {
                endWeight += weight
            } else {
                let nextIdx = entry.word.index(entry.word.startIndex, offsetBy: prefixLength)
                if let keyIdx = alphabet.keyIndex(for: entry.word[nextIdx]) {
                    counts[keyIdx] += weight
                }
            }
            index += 1
        }

        if total > 0 {
            return PrefixPrediction(
                letterProbabilities: counts.map { $0 / total },
                endOfWordProbability: endWeight / total,
                isKnownPrefix: true,
                alphabet: alphabet
            )
        }
        // Prefix not found (likely already contains a typo): fall back to character bigrams.
        if let last = keys.last {
            return bigramPredictions[Int(last)]
        }
        return initialPrediction
    }

    /// Blends unigram prefix letter probabilities with contextual next-word and prefix predictions
    /// from the surrounding sentence so border taps favor contextually expected keys.
    func nextKeyPrediction(for prefix: String, in context: SurroundingContext?,
                           contextModel: ContextLanguageModel = .shared) -> PrefixPrediction {
        let base = nextKeyPrediction(for: prefix)
        guard let context, contextModel.isLoaded, context.hasNeighborWords else { return base }

        let alphaCount = alphabetCount
        let normalized = language.lowercased(prefix.replacingOccurrences(of: "’", with: "'"))
        let keys = alphabet.keyIndices(for: normalized)

        var contextCounts = Array(repeating: 0.0, count: alphaCount)
        var contextTotal = 0.0

        if keys.isEmpty {
            let predictions = contextModel.nextWordPredictions(in: context, limit: 12)
            for (rank, word) in predictions.enumerated() {
                guard let firstChar = word.first, let keyIdx = alphabet.keyIndex(for: firstChar) else { continue }
                let weight = 1.0 / Double(rank + 1)
                contextCounts[keyIdx] += weight
                contextTotal += weight
            }
            guard contextTotal > 0 else { return base }
            let blended = (0..<alphaCount).map { i in
                0.55 * base.letterProbabilities[i] + 0.45 * (contextCounts[i] / contextTotal)
            }
            return PrefixPrediction(letterProbabilities: blended, endOfWordProbability: base.endOfWordProbability, alphabet: alphabet)
        }

        let lookup = normalized
        let prefixCount = lookup.count
        let matches = contextModel.prefixPredictions(for: lookup, in: context, limit: 10)
        for item in matches {
            let lower = language == .english ? Self.lexicalKey(item.word) : language.lowercased(item.word)
            guard lower.count > prefixCount else { continue }
            var idx = lower.index(lower.startIndex, offsetBy: prefixCount)
            while idx < lower.endIndex && lower[idx] == "'" {
                idx = lower.index(after: idx)
            }
            guard idx < lower.endIndex, let keyIdx = alphabet.keyIndex(for: lower[idx]) else { continue }
            let weight = exp(min(item.fit, 10.0) * 0.45)
            contextCounts[keyIdx] += weight
            contextTotal += weight
        }

        let exactFit = contextModel.contextualFit(for: lookup, in: context)
        var endProb = base.endOfWordProbability
        if exactFit > 2.5 && commonWords[lookup] != nil {
            endProb = min(0.95, max(endProb, 0.25 + min(0.55, exactFit * 0.05)))
        }
        let remainingMass = max(0.0, 1.0 - endProb)
        let baseLetterSum = base.letterProbabilities.reduce(0, +)

        guard contextTotal > 0 else {
            if baseLetterSum > 0 && abs(baseLetterSum - remainingMass) > 0.0001 {
                let scale = remainingMass / baseLetterSum
                return PrefixPrediction(
                    letterProbabilities: base.letterProbabilities.map { $0 * scale },
                    endOfWordProbability: endProb,
                    isKnownPrefix: base.isKnownPrefix,
                    alphabet: alphabet
                )
            }
            return PrefixPrediction(letterProbabilities: base.letterProbabilities, endOfWordProbability: endProb,
                                    isKnownPrefix: base.isKnownPrefix, alphabet: alphabet)
        }
        let blended = (0..<alphaCount).map { i -> Double in
            let baseNorm = baseLetterSum > 0 ? base.letterProbabilities[i] / baseLetterSum : 0
            let contextNorm = contextCounts[i] / contextTotal
            return remainingMass * (0.50 * baseNorm + 0.50 * contextNorm)
        }
        return PrefixPrediction(letterProbabilities: blended, endOfWordProbability: endProb,
                                isKnownPrefix: base.isKnownPrefix, alphabet: alphabet)
    }

    // Most display spellings differ only in case. For the remainder
    // (e.g. "Wi-Fi"), restore the vocabulary spelling before lookup.
    private static let lexicalForms = canonicalCompletions.reduce(into: [String: String]()) { result, pair in
        let display = pair.value.lowercased()
        if display != pair.key { result[display] = pair.key }
    }

    static func lexicalKey(_ display: String) -> String {
        let lower = display.lowercased()
        return lexicalForms[lower] ?? lower
    }

    static func displayWord(_ lower: String) -> String {
        if lower == "i" || lower.hasPrefix("i'") { return "I" + lower.dropFirst() }
        return canonicalCompletions[lower] ?? lower
    }

    func displayWord(for lower: String) -> String {
        if language == .english {
            return Self.displayWord(lower)
        }
        return canonicalForms[lower] ?? lower
    }

    static func isExcludedCompletion(_ word: String) -> Bool {
        let lower = word.lowercased()
        return excludedTokens.contains(lower) || excludedCompletions.contains(lower)
    }

    private static func withoutApostrophes(_ word: String) -> String {
        word.utf8.contains(39) ? word.replacingOccurrences(of: "'", with: "") : word
    }

    // The swipe index groups words by their first and last letters.
    // Reuse it for uncommon exact spellings and longer prefixes without
    // building another dictionary in the keyboard extension.
    private func matchingEntries(_ lower: String, exact: Bool) -> [CompactEntry] {
        let keys = alphabet.keyIndices(for: lower)
        guard keys.count >= (exact ? 2 : 4), let first = keys.first, let last = keys.last else { return [] }
        let alphaCount = alphabetCount
        let firstBucket = Int(first) * alphaCount
        let bucket = firstBucket + Int(last)
        let start = bucketOffsets[exact ? bucket : firstBucket]
        let end = bucketOffsets[exact ? bucket + 1 : firstBucket + alphaCount]
        var matches = [CompactEntry]()
        if language == .english {
            let bytes = Array(lower.utf8)
            utf8Data.withUnsafeBytes { raw in
                let words = raw.bindMemory(to: UInt8.self)
                search: for i in start..<end {
                    let entry = entries[i]
                    guard exact ? entry.wordLength == bytes.count : entry.wordLength > bytes.count else { continue }
                    let offset = Int(entry.wordOffset)
                    for j in bytes.indices where (words[offset + j] | 32) != bytes[j] { continue search }
                    matches.append(entry)
                    if exact { break }
                }
            }
            return matches
        }
        let foldedTarget = alphabet.fold(lower)
        for i in start..<end {
            let entry = entries[i]
            if exact {
                // Compare keys before decoding the few words that match.
                guard Int(entry.tapCount) == keys.count else { continue }
                let offset = Int(entry.keyOffset) + (Int(entry.keyCount) == keys.count ? 0 : Int(entry.keyCount))
                guard keys.indices.allSatisfy({ keyBytes[offset + $0] == keys[$0] }) else { continue }
            }
            let raw = word(atOffset: entry.wordOffset, length: entry.wordLength)
            let candLower = language.lowercased(raw)
            if exact {
                if candLower == lower {
                    matches.append(entry)
                    break
                }
            } else {
                if candLower.count > lower.count && (candLower.hasPrefix(lower) || alphabet.fold(candLower).hasPrefix(foldedTarget)) {
                    matches.append(entry)
                }
            }
        }
        return matches
    }

    // The first/last index includes spellings beyond commonWords.
    func containsSpelling(_ lower: String) -> Bool {
        !matchingEntries(lower, exact: true).isEmpty
    }

    /// Common words, most often used first, that have one letter more than `typed`. Tries each letter
    /// in each position, which is cheap for the short words that the typo index leaves out.
    func commonSpellings(missingLetterFrom typed: String) -> [String] {
        var ranked = [String: Int]()
        let letters = Array(typed)
        let folded = alphabet.fold(typed)
        for i in 0...letters.count {
            for key in alphabet.keys {
                var longer = letters
                longer.insert(key, at: i)
                let word = String(longer)
                if let rank = commonWords[word] { ranked[word] = rank }
            }
        }
        // Then the same for words with an accent, which are indexed without it.
        let bare = Array(folded)
        for i in 0...bare.count {
            for key in alphabet.keys {
                var longer = bare
                longer.insert(key, at: i)
                for word in foldedSpellings[String(longer)] ?? [] {
                    let lower = language.lowercased(word)
                    if let rank = commonWords[lower] { ranked[lower] = rank }
                }
            }
        }
        return ranked.sorted { ($0.value, $0.key) < ($1.value, $1.key) }.map(\.key)
    }

    func longerSpellings(for prefix: String) -> [String] {
        // Byte offset is frequency order in the vocabulary file.
        let ordered = matchingEntries(prefix, exact: false).sorted { $0.wordOffset < $1.wordOffset }
        return ordered.prefix(6).compactMap {
            let raw = word(atOffset: $0.wordOffset, length: $0.wordLength)
            let lower = language.lowercased(raw)
            if language == .english {
                return Self.isExcludedCompletion(lower) ? nil : Self.displayWord(lower)
            }
            return canonicalForms[lower] ?? raw
        }
    }

    func forEachSimilarSpelling(to typed: String, visit: (String) -> Void) {
        let mask = language == .english ? Self.asciiLetterMask(typed) : alphabet.letterMask(typed)
        guard mask != 0 else { return }
        let n = typed.count
        for entry in completionEntries where entry.rank < 12_000 && entry.letters != 0 {
            if language == .english {
                let length = Int(entry.wordLength)
                guard length >= 5, abs(length - n) <= 2,
                      (entry.letters & ~mask).nonzeroBitCount <= min(2, 2 + length - n),
                      (mask & ~entry.letters).nonzeroBitCount <= min(2, 2 + n - length) else { continue }
                visit(word(atOffset: entry.wordOffset, length: entry.wordLength).lowercased())
            } else {
                // Quick bitmask pre-filter before decoding UTF-8 string.
                guard (entry.letters & ~mask).nonzeroBitCount <= 2,
                      (mask & ~entry.letters).nonzeroBitCount <= 2 else { continue }
                let decoded = language.lowercased(word(atOffset: entry.wordOffset, length: entry.wordLength))
                let length = decoded.count
                guard length >= 5, abs(length - n) <= 2,
                      (entry.letters & ~mask).nonzeroBitCount <= min(2, 2 + length - n),
                      (mask & ~entry.letters).nonzeroBitCount <= min(2, 2 + n - length) else { continue }
                visit(decoded)
            }
        }
    }

    /// English words outside `commonWords` that keep the first or last letter of `typed`, as
    /// nearly every misspelling does. `completionEntries` leaves out rare words that the
    /// predictor doesn't know, so this reads the swipe index, which has the whole vocabulary.
    @inline(__always)
    private func forEachRareEntry(near typed: [UInt8], lengthDifference: Int,
                                  visit: (UnsafeBufferPointer<UInt8>) -> Void) {
        guard language == .english, let first = typed.first, let last = typed.last,
              typed.allSatisfy({ (97...122).contains($0) }) else { return }
        let alphaCount = alphabetCount, start = Int(first) - 97, end = Int(last) - 97
        utf8Data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            func scan(_ bucket: Int) {
                for index in bucketOffsets[bucket]..<bucketOffsets[bucket + 1] {
                    let entry = entries[index]
                    guard entry.wordOffset >= rareOffset,
                          abs(Int(entry.wordLength) - typed.count) <= lengthDifference else { continue }
                    let offset = Int(entry.wordOffset)
                    visit(UnsafeBufferPointer(rebasing: bytes[offset..<(offset + Int(entry.wordLength))]))
                }
            }
            for letter in 0..<alphaCount {
                scan(start * alphaCount + letter)
                if letter != start { scan(letter * alphaCount + end) }
            }
        }
    }

    // Skips words with an apostrophe and ones that are common in another letter case.
    private func rareWord(_ letters: UnsafeBufferPointer<UInt8>) -> String? {
        guard letters.allSatisfy({ (97...122).contains($0 | 32) }) else { return nil }
        let word = String(decoding: letters.map { $0 | 32 }, as: UTF8.self)
        return commonWords[word] == nil ? word : nil
    }

    /// Rare English words that share enough letters to be two edits away.
    func forEachRareSpelling(similarTo typed: String, visit: (String) -> Void) {
        let mask = UInt32(truncatingIfNeeded: Self.asciiLetterMask(typed))
        let typed = Array(typed.utf8)
        forEachRareEntry(near: typed, lengthDifference: 2) { letters in
            let longer = letters.count - typed.count
            var seen: UInt32 = 0
            for letter in letters { seen |= 1 << UInt32((letter | 32) &- 97) }
            guard (seen & ~mask).nonzeroBitCount <= min(2, 2 + longer),
                  (mask & ~seen).nonzeroBitCount <= min(2, 2 - longer), let word = rareWord(letters) else { return }
            visit(word)
        }
    }

    /// Rare English words that are one substitution, swap, missing letter or extra letter away.
    func forEachRareSpelling(oneEditFrom typed: String, visit: (String) -> Void) {
        let typed = Array(typed.utf8)
        forEachRareEntry(near: typed, lengthDifference: 1) { letters in
            let shorter = min(typed.count, letters.count)
            var same = 0
            while same < shorter, letters[same] | 32 == typed[same] { same += 1 }
            var tail = 0
            while tail < shorter - same, letters[letters.count - 1 - tail] | 32 == typed[typed.count - 1 - tail] { tail += 1 }
            let typedLeft = typed.count - same - tail, left = letters.count - same - tail
            let swapped = typedLeft == 2 && left == 2 && letters[same] | 32 == typed[same + 1]
                && letters[same + 1] | 32 == typed[same]
            guard max(typedLeft, left) == 1 || swapped, let word = rareWord(letters) else { return }
            visit(word)
        }
    }

    /// Every spelling with one letter near each tap. `costs` holds `alphabetCount` values
    /// per tap. Apostrophes don't use a tap. The first/last-letter index rules
    /// out most of the vocabulary before any spelling is read.
    func forEachSpelling(nearTaps costs: [Float], limit: Float,
                         visit: (_ word: String, _ rank: Int, _ cost: Double) -> Void) {
        let alphaCount = alphabetCount
        let count = costs.count / alphaCount
        guard count > 1 else { return }
        if language == .english {
            utf8Data.withUnsafeBytes { raw in
                let bytes = raw.bindMemory(to: UInt8.self)
                costs.withUnsafeBufferPointer { costs in
                    for first in 0..<alphaCount where costs[first] <= limit {
                        for last in 0..<alphaCount where costs[first] + costs[(count - 1) * alphaCount + last] <= limit {
                            search: for index in bucketOffsets[first * alphaCount + last]..<bucketOffsets[first * alphaCount + last + 1] {
                                let entry = entries[index]
                                let length = Int(entry.wordLength)
                                guard length == count || length == count + 1 else { continue }
                                var total: Float = 0
                                var tap = 0
                                for position in 0..<length {
                                    let byte = bytes[Int(entry.wordOffset) + position]
                                    if byte == 39 { continue }
                                    let letter = Int(byte | 32) - 97
                                    guard tap < count, (0..<alphaCount).contains(letter) else { continue search }
                                    total += costs[tap * alphaCount + letter]
                                    guard total <= limit else { continue search }
                                    tap += 1
                                }
                                guard tap == count else { continue }
                                let word = word(atOffset: entry.wordOffset, length: entry.wordLength).lowercased()
                                visit(word, commonWords[word] ?? max(12_000, Int(entry.wordOffset) / 8), Double(total))
                            }
                        }
                    }
                }
            }
            return
        }

        // Decode and lowercase only the candidates that fit the taps.
        costs.withUnsafeBufferPointer { costs in
            for first in 0..<alphaCount where costs[first] <= limit {
                for last in 0..<alphaCount where costs[first] + costs[(count - 1) * alphaCount + last] <= limit {
                    search: for index in bucketOffsets[first * alphaCount + last]..<bucketOffsets[first * alphaCount + last + 1] {
                        let entry = entries[index]
                        guard Int(entry.tapCount) == count else { continue }
                        let swipeCount = Int(entry.keyCount)
                        let start = Int(entry.keyOffset) + (swipeCount == count ? 0 : swipeCount)
                        var total: Float = 0
                        for tap in 0..<count {
                            total += costs[tap * alphaCount + Int(keyBytes[start + tap])]
                            if total > limit { continue search }
                        }
                        let lower = language.lowercased(word(atOffset: entry.wordOffset, length: entry.wordLength))
                        visit(lower, commonWords[lower] ?? max(12_000, Int(entry.wordOffset) / 10), Double(total))
                    }
                }
            }
        }
    }

    // One slip anywhere in the first four letters preserves at least
    // three in order. A dropped tap can also leave just those three.
    private static func typoStartKeys(_ keys: [UInt8], alphaCount: Int) -> [Int] {
        guard keys.count >= 3 else { return [] }
        let k0 = Int(keys[0]), k1 = Int(keys[1]), k2 = Int(keys[2])
        func encode(_ a: Int, _ b: Int, _ c: Int) -> Int {
            (a * alphaCount + b) * alphaCount + c
        }
        var result = [encode(k0, k1, k2)]
        if keys.count >= 4 {
            let k3 = Int(keys[3])
            for other in [encode(k0, k1, k3), encode(k0, k2, k3), encode(k1, k2, k3)] where !result.contains(other) {
                result.append(other)
            }
        }
        return result
    }

    private func postings(for key: Int) -> ArraySlice<UInt16> {
        typoStarts[Int(typoOffsets[key])..<Int(typoOffsets[key + 1])]
    }

    func typoCompletions(for typed: String, limit: Int,
                         cost: (String) -> Double?) -> [(word: String, cost: Double)] {
        guard limit > 0 else { return [] }
        let keys = alphabet.keyIndices(for: typed)
        guard keys.count >= 3 else { return [] }
        var offsets = Set<UInt16>()
        for key in Self.typoStartKeys(keys, alphaCount: alphabetCount) {
            offsets.formUnion(postings(for: key))
        }
        var results = [(word: String, cost: Double)]()
        // Overlapping lists must be deduplicated and restored to frequency
        // order. Only full spelling matches consume the candidate budget.
        let candidates = offsets.map { completionEntries[Int($0)] }.sorted { $0.rank < $1.rank }
        for item in candidates {
            if item.rank >= 15_000 && predictor == nil { break }
            let rawWord = word(atOffset: item.wordOffset, length: item.wordLength)
            let lower = language.lowercased(rawWord)
            let probe = language == .english ? Self.withoutApostrophes(lower) : alphabet.fold(Self.withoutApostrophes(lower))
            guard let value = cost(probe) else { continue }
            let display = language == .english ? (Self.canonicalCompletions[lower] ?? rawWord) : (canonicalForms[lower] ?? rawWord)
            results.append((display, value))
            if results.count == limit { break }
        }
        return results
    }

    func completions(forPrefix prefix: String, limit: Int = 5) -> [(word: String, rank: Int)] {
        guard limit > 0, let firstChar = prefix.first, let letterIdx = alphabet.keyIndex(for: firstChar) else { return [] }
        let start = completionOffsets[letterIdx]
        let end = completionOffsets[letterIdx + 1]
        var result = [(word: String, rank: Int)]()
        result.reserveCapacity(limit)
        if language == .english {
            let prefixBytes = Array(prefix.utf8)
            let prefixLen = prefixBytes.count
            utf8Data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                let totalBytes = raw.count
                for idx in start..<end {
                    let item = completionEntries[idx]
                    if item.rank >= 15_000 && (prefixLen < 4 || predictor == nil) { break }
                    let wordLen = Int(item.wordLength)
                    guard wordLen > prefixLen else { continue }
                    let wordStart = Int(item.wordOffset)
                    guard wordStart + wordLen <= totalBytes else { continue }
                    var matched = true
                    for i in 0..<prefixLen {
                        let wb = base[wordStart + i]
                        let lowerW = (65...90).contains(wb) ? (wb | 32) : wb
                        if lowerW != prefixBytes[i] {
                            matched = false
                            break
                        }
                    }
                    if matched {
                        let rawWord = String(decoding: UnsafeBufferPointer(start: base.advanced(by: wordStart), count: wordLen), as: UTF8.self)
                        let display = Self.canonicalCompletions[rawWord.lowercased()] ?? rawWord
                        result.append((display, Int(item.rank)))
                        if result.count >= limit { break }
                    }
                }
            }
            return result
        }

        // Generalized diacritic-tolerant prefix matching for all other languages.
        let lowerPrefix = language.lowercased(prefix)
        let foldedPrefix = alphabet.fold(lowerPrefix)
        let prefixCount = lowerPrefix.count
        for idx in start..<end {
            let item = completionEntries[idx]
            if item.rank >= 15_000 && (prefixCount < 4 || predictor == nil) { break }
            let rawWord = word(atOffset: item.wordOffset, length: item.wordLength)
            let lowerWord = language.lowercased(rawWord)
            guard lowerWord.count > prefixCount else { continue }
            if lowerWord.hasPrefix(lowerPrefix) || alphabet.fold(lowerWord).hasPrefix(foldedPrefix) {
                let display = canonicalForms[lowerWord] ?? rawWord
                result.append((display, Int(item.rank)))
                if result.count >= limit { break }
            }
        }
        return result
    }
}

/// Compares the finger's path to polylines through the displayed letters.
/// Coordinates use key widths and row heights. Only the empty split gap shrinks.
struct SwipeDecoder: Sendable {
    private struct Point: Sendable {
        let x, y: Double
        func squaredDistance(_ other: Point) -> Double {
            let dx = x - other.x, dy = y - other.y
            return dx * dx + dy * dy
        }
        func toward(_ other: Point, by t: Double) -> Point {
            Point(x: x + (other.x - x) * t, y: y + (other.y - y) * t)
        }
    }

    let language: KeyboardLanguage
    let alphabet: KeyboardAlphabet
    private let pitch: CGSize
    private let gapStart, gapEnd: Double
    private let topRowY, bottomRowY: Double
    private let modelOriginX: Double
    private var centers: [[Point]]
    private let physicalCenters: [[Point]]

    init(keys: [(String, CGRect)], language: KeyboardLanguage = .english) {
        self.language = language
        let alphabet = language.alphabet
        self.alphabet = alphabet
        pitch = keys.first?.1.size ?? CGSize(width: 1, height: 1)

        // Find any duplicated center keys (e.g. G/V on 10-col split, or center keys on 11-col split)
        // to measure and collapse the empty split gap consistently across every language.
        var xsByLetter = [String: [Double]]()
        for (letter, frame) in keys {
            xsByLetter[letter, default: []].append(Double(frame.midX))
        }
        var foundGapStart = 0.0
        var foundGapEnd = 0.0
        if let gs = xsByLetter["g"], gs.count >= 2 {
            foundGapStart = gs.min() ?? 0
            foundGapEnd = gs.max() ?? 0
        } else {
            // Find the widest duplicated key pair (for Cyrillic, Arabic, etc.)
            var widest = 0.0
            for xs in xsByLetter.values where xs.count >= 2 {
                if let lo = xs.min(), let hi = xs.max(), hi - lo > widest {
                    widest = hi - lo
                    foundGapStart = lo
                    foundGapEnd = hi
                }
            }
        }
        gapStart = foundGapStart
        gapEnd = foundGapEnd

        let ys = keys.map { Double($0.1.midY) }
        topRowY = ys.min() ?? 0
        bottomRowY = ys.max() ?? 0

        // Compute left edge of the full column grid for generalized modelPoint mapping.
        // Layouts whose widest row is inset (e.g. Greek 9/9/7 on a 10-column grid) must
        // subtract that row inset so continuous strokes align with the trained key centers.
        let minX = keys.map { Double($0.1.minX) }.min() ?? 0
        let minInset = language.letterRows.map { Double(language.columnCount - $0.count) / 2.0 }.min() ?? 0
        modelOriginX = minX - minInset * Double(pitch.width)

        var mappedCenters = Array(repeating: [Point](), count: alphabet.count)
        var physical = language == .english ? [] : Array(repeating: [Point](), count: alphabet.count)
        for (letter, frame) in keys {
            guard let first = letter.first, let idx = alphabet.keyIndex(for: first) else { continue }
            if language != .english {
                physical[idx].append(Point(x: frame.midX / pitch.width, y: frame.midY / pitch.height))
                // Both copies of a center key project to one model column. Keep both
                // physical targets for touch-down and lift-off, but score the path once.
                if gapEnd > gapStart && !mappedCenters[idx].isEmpty { continue }
            }
            let center = Self.normalizePoint(
                CGPoint(x: frame.midX, y: frame.midY),
                pitch: pitch, gapStart: gapStart, gapEnd: gapEnd,
                topRowY: topRowY, bottomRowY: bottomRowY, language: language
            )
            mappedCenters[idx].append(center)
        }
        self.centers = mappedCenters
        physicalCenters = physical
    }

    private static func normalizePoint(_ p: CGPoint, pitch: CGSize,
                                       gapStart: Double, gapEnd: Double,
                                       topRowY: Double, bottomRowY: Double, language: KeyboardLanguage) -> Point {
        let span = gapEnd - gapStart
        // English templates retain a small offset between physical routes.
        let compressed = language == .english ? max(0, span - 0.35 * pitch.width) : span
        let progress = min(1, max(0, (Double(p.x) - gapStart) / max(span, 1)))
        let rawY = Double(p.y)
        // Continuous vertical compression avoids abrupt discontinuities when a finger
        // crosses the top number-row band or mildly overshoots below the bottom row.
        let adjustedY: Double
        let topBand = 1.35 * Double(pitch.height)
        let bottomBand = 1.0 * Double(pitch.height)
        if rawY < topRowY {
            let up = topRowY - rawY
            if up <= topBand {
                adjustedY = topRowY - up * 0.05
            } else {
                adjustedY = topRowY - topBand * 0.05 - (up - topBand)
            }
        } else if rawY > bottomRowY {
            let down = rawY - bottomRowY
            if down <= bottomBand {
                adjustedY = bottomRowY + down * 0.35
            } else {
                adjustedY = bottomRowY + bottomBand * 0.35 + (down - bottomBand)
            }
        } else {
            adjustedY = rawY
        }
        return Point(x: (Double(p.x) - compressed * progress) / Double(pitch.width), y: adjustedY / Double(pitch.height))
    }

    private func normalize(_ p: CGPoint) -> Point {
        Self.normalizePoint(p, pitch: pitch, gapStart: gapStart, gapEnd: gapEnd,
                            topRowY: topRowY, bottomRowY: bottomRowY, language: language)
    }

    // The learned model uses `cols` columns (10 or 11) and three rows. Map duplicated
    // center keys to the same column.
    private func modelPoint(_ p: CGPoint) -> CGPoint {
        let cols = Double(language.columnCount)
        let y = (Double(p.y) - topRowY) / Double(pitch.height) + 0.5
        if gapEnd > gapStart {
            let gap = min(max(0, Double(p.x) - gapStart), gapEnd - gapStart)
            let mid = cols / 2.0
            let x = (Double(p.x) - gapStart - gap) / Double(pitch.width) + mid
            return CGPoint(x: min(cols, max(0, x)), y: min(3, max(0, y)))
        }
        let x = (Double(p.x) - modelOriginX) / Double(pitch.width)
        return CGPoint(x: min(cols, max(0, x)), y: min(3, max(0, y)))
    }

    private func nearby(_ p: Point, radiusSq: Double = 2.4, limit: Int = 6) -> [Int] {
        var found = [(index: Int, dist: Double)]()
        found.reserveCapacity(8)
        for index in centers.indices {
            var best = Double.infinity
            for center in centers[index] {
                let d = p.squaredDistance(center)
                if d < best { best = d }
            }
            if best < radiusSq { found.append((index, best)) }
        }
        found.sort { $0.dist < $1.dist }
        if found.count > limit { found.removeSubrange(limit...) }
        return found.map(\.index)
    }

    private func closestKey(_ p: Point) -> Int? {
        var bestIndex: Int?
        var bestDistance = Double.infinity
        for index in centers.indices {
            for center in centers[index] {
                let d = p.squaredDistance(center)
                if d < bestDistance {
                    bestDistance = d
                    bestIndex = index
                }
            }
        }
        return bestIndex
    }

    private static let intervals = 24
    private static let closeFit = 0.10

    // Uniform arc-length samples make recognition independent of finger speed.
    private static func sample(_ path: [Point], length: Double, into result: inout [Point]) {
        result.removeAll(keepingCapacity: true)
        var segment = 1
        var start = 0.0
        var distance = path[0].squaredDistance(path[1]).squareRoot()
        for i in 0...intervals {
            let position = Double(i) * length / Double(intervals)
            while start + distance < position && segment < path.count - 1 {
                start += distance
                segment += 1
                distance = path[segment - 1].squaredDistance(path[segment]).squareRoot()
            }
            result.append(path[segment - 1].toward(path[segment], by: (position - start) / max(0.0001, distance)))
        }
    }

    private static func pointToSegmentSquaredDistance(_ p: Point, _ a: Point, _ b: Point) -> Double {
        let abx = b.x - a.x, aby = b.y - a.y
        let abLenSq = abx * abx + aby * aby
        if abLenSq < 1e-8 { return p.squaredDistance(a) }
        let t = min(1.0, max(0.0, ((p.x - a.x) * abx + (p.y - a.y) * aby) / abLenSq))
        return p.squaredDistance(Point(x: a.x + abx * t, y: a.y + aby * t))
    }

    private static func normalizeShape(_ points: [Point], into result: inout [Point]) {
        result.removeAll(keepingCapacity: true)
        var cx = 0.0, cy = 0.0
        for p in points { cx += p.x; cy += p.y }
        let count = Double(points.count)
        cx /= count; cy /= count
        var variance = 0.0
        for p in points {
            let dx = p.x - cx, dy = p.y - cy
            variance += dx * dx + dy * dy
        }
        let scale = max(0.5, (variance / count).squareRoot())
        for p in points {
            result.append(Point(x: (p.x - cx) / scale, y: (p.y - cy) / scale))
        }
    }

    private static func softSquared(_ squaredDistance: Double, deadZone: Double, cap: Double) -> Double {
        let distance = squaredDistance.squareRoot()
        if distance <= deadZone { return 0 }
        let excess = distance - deadZone
        return min(excess * excess, cap)
    }

    // Trims a short terminal lift-off hook (~0.55 keys) from multi-key strokes so a small
    // flick while lifting off doesn't drop the intended ending letter.
    private static func trimmedForHook(_ trace: [Point], totalLength: Double) -> (trace: [Point], length: Double)? {
        guard trace.count >= 3, totalLength > 2.2 else { return nil }
        let targetTrim = min(0.65, totalLength * 0.14)
        var accumulated = 0.0
        var index = trace.count - 1
        while index > 1 {
            let segment = trace[index].squaredDistance(trace[index - 1]).squareRoot()
            if accumulated + segment >= targetTrim {
                let remaining = targetTrim - accumulated
                let t = remaining / max(0.0001, segment)
                let cutPoint = trace[index].toward(trace[index - 1], by: t)
                var trimmed = Array(trace[0..<index])
                trimmed.append(cutPoint)
                return (trimmed, totalLength - targetTrim)
            }
            accumulated += segment
            index -= 1
        }
        return nil
    }

    private static func runDTW(_ samples: [Point], _ sampleShape: [Point],
                               _ template: [Point], _ templateShape: [Point],
                               budget: Double, prevRow: inout [Double], currRow: inout [Double]) -> Double? {
        let count = samples.count
        let band = 2
        for j in 0..<count { prevRow[j] = Double.infinity }
        let loc0 = min(samples[0].squaredDistance(template[0]), 3.8)
        let shp0 = min(sampleShape[0].squaredDistance(templateShape[0]), 2.5)
        prevRow[0] = 2.2 * loc0 + 0.35 * shp0
        for i in 1..<count {
            let jLo = max(0, i - band)
            let jHi = min(count - 1, i + band)
            for j in max(0, jLo - 1)...min(count - 1, jHi + 1) { currRow[j] = Double.infinity }
            var rowMin = Double.infinity
            let si = samples[i], ssi = sampleShape[i]
            for j in jLo...jHi {
                var prev = prevRow[j] + 0.09
                if j > 0 {
                    let diag = prevRow[j - 1]
                    if diag < prev { prev = diag }
                    let left = currRow[j - 1] + 0.09
                    if left < prev { prev = left }
                }
                let loc = min(si.squaredDistance(template[j]), 3.8)
                let shp = min(ssi.squaredDistance(templateShape[j]), 2.5)
                let cost = prev + 2.2 * loc + 0.35 * shp
                currRow[j] = cost
                if cost < rowMin { rowMin = cost }
            }
            swap(&prevRow, &currRow)
            if rowMin >= budget { return nil }
        }
        return prevRow[count - 1] / Double(count)
    }

    private struct Motion {
        let start, finish: Point
        let keyCount: Int?
        let nearestSample: [Double]
    }

    // Measure slowdowns before closing the split gap. Otherwise every crossing
    // looks like a pause over the center column. Only infer a key count when
    // the stroke clearly accelerates from touch-down and slows at lift-off.
    private func motion(_ input: [CGPoint], first: CGPoint, last: CGPoint) -> Motion {
        func point(_ p: CGPoint) -> Point {
            Point(x: p.x / pitch.width, y: p.y / pitch.height)
        }
        let start = point(first), finish = point(last)
        let trace = input.map(point)
        let nearestSample = physicalCenters.map { targets in
            targets.reduce(1.0) { best, target in
                trace.reduce(best) { min($0, $1.squaredDistance(target)) }
            }
        }
        let endpoints = Motion(start: start, finish: finish, keyCount: nil, nearestSample: nearestSample)
        guard input.count >= 7 else { return endpoints }
        let steps = zip(input, input.dropFirst()).map { a, b in
            hypot((a.x - b.x) / pitch.width, (a.y - b.y) / pitch.height)
        }
        guard let rise = steps.prefix(5).max(), let fall = steps.suffix(5).max(),
              steps[0] < 0.5 * rise, steps[steps.count - 1] < 0.5 * fall else {
            return endpoints
        }
        var count = 2
        for i in 3..<(input.count - 3) {
            // Local minimum of the two steps around this sample, with a
            // distinct faster stretch on each side. Ignore stationary jitter.
            guard steps[i] <= steps[i - 2], steps[i - 1] < steps[i + 1],
                  let approach = steps[max(0, i - 5)..<(i - 1)].max(),
                  let departure = steps[(i + 1)..<min(steps.count, i + 5)].max(),
                  min(approach, departure) > 0.05,
                  steps[i - 1] < 0.6 * approach, steps[i] < 0.6 * departure else { continue }
            // A short release flick after a pause is still the same key.
            if i >= input.count - 9, trace[i].squaredDistance(finish) < 0.5 {
                return Motion(start: start, finish: trace[i], keyCount: count, nearestSample: nearestSample)
            }
            count += 1
        }
        return Motion(start: start, finish: finish, keyCount: count, nearestSample: nearestSample)
    }

    private struct Candidate {
        let word: String
        var score: Double
        let geometry: Double
        let error: Double
        let lastKeyOverride: UInt8?
        let endpointPenalty: Double
    }

    // Evenly spaced samples carry little evidence of slowing down at a turn.
    // In that case give the endpoints more say. Measure before closing the split
    // gap so crossing it doesn't look like a pause.
    private func endpointWeight(_ input: [CGPoint]) -> Double {
        guard input.count > 2 else { return 0 }
        let steps = zip(input, input.dropFirst()).map { a, b in
            hypot((a.x - b.x) / pitch.width, (a.y - b.y) / pitch.height)
        }
        let sum = steps.reduce(0, +)
        guard sum > 0 else { return 0 }
        let mean = sum / Double(steps.count)
        let variation = steps.reduce(0) { $0 + abs($1 - mean) } / sum
        return max(0, 1 - 1.6 * variation)
    }

    func candidates(for input: [CGPoint], lexicon: SwipeLexicon = .shared,
                    extraBuckets: [Int: [SwipeLexicon.Entry]] = [:],
                    context: SurroundingContext? = nil,
                    before: String? = nil,
                    contextModel: ContextLanguageModel = .shared) -> [String] {
        guard let first = input.first, let last = input.last else { return [] }
        let alphaCount = lexicon.alphabetCount
        let origin = normalize(first), end = normalize(last)
        var trace = [origin]
        var length = 0.0
        var maxDisplacementSq = 0.0
        for touch in input.dropFirst() {
            let point = normalize(touch)
            let distance = trace[trace.count - 1].squaredDistance(point).squareRoot()
            guard distance > 0.08 else { continue }
            trace.append(point)
            length += distance
            let dispSq = origin.squaredDistance(point)
            if dispSq > maxDisplacementSq { maxDisplacementSq = dispSq }
        }
        guard trace.count > 1, length > 0.30 else { return [] }
        let isEnglish = lexicon.language == .english
        let isSplit = gapEnd > gapStart
        // Reject same-key back-and-forth jitter regardless of cumulative length;
        // real start==end words (e.g. "pop", "dad", "did", Persian "کمک") travel away to a neighbor key.
        let sameKey = closestKey(origin) == closestKey(end)
        if sameKey && maxDisplacementSq < (isEnglish ? 0.52 : 0.42) { return [] }
        if !sameKey && maxDisplacementSq < 0.11 { return [] }

        let gesture: SwipeModel.Prediction?
        let movement: Motion?
        if let model = lexicon.swipeModel, model.keyCount == alphaCount {
            movement = isEnglish || physicalCenters.isEmpty ? nil : motion(input, first: first, last: last)
            // A swipe confined to one half has no artificial density spike.
            let oneSide = isSplit && movement?.keyCount != nil
                && (input.allSatisfy { $0.x <= gapStart } || input.allSatisfy { $0.x >= gapEnd })
            gesture = model.predict(input.map(modelPoint), split: isSplit && !oneSide)
        } else {
            movement = nil
            gesture = nil
        }
        // Allow more lift-off error when the gesture model can check the path.
        let modeledEnglish = isEnglish && gesture != nil
        let endpointWeight = modeledEnglish ? endpointWeight(input) : 0
        let starts = modeledEnglish ? nearby(origin, radiusSq: 3.5, limit: 8) : nearby(origin)
        var ends: [Int]
        if modeledEnglish {
            ends = nearby(end, radiusSq: 4.8, limit: 10)
        } else if gesture != nil {
            ends = nearby(end, radiusSq: 3.5, limit: 8)
        } else {
            ends = nearby(end)
        }
        let hook = Self.trimmedForHook(trace, totalLength: length)
        if let hookEnd = hook?.trace.last {
            for index in nearby(hookEnd, radiusSq: 1.4, limit: 2) where !ends.contains(index) {
                ends.append(index)
            }
        }
        guard !starts.isEmpty, !ends.isEmpty else { return [] }

        var samples = [Point]()
        Self.sample(trace, length: length, into: &samples)
        var sampleShape = [Point]()
        Self.normalizeShape(samples, into: &sampleShape)

        var hookSamples = [Point]()
        var hookSampleShape = [Point]()
        if let hook {
            Self.sample(hook.trace, length: hook.length, into: &hookSamples)
            Self.normalizeShape(hookSamples, into: &hookSampleShape)
        }

        // Segment-based proximity lets fast swipes pass over a key without landing a sample
        // right on its center, and a small dead zone forgives grazing a key's edge.
        let misses = centers.map { locations in
            locations.map { target -> Double in
                var best = 4.0
                for i in 0..<(trace.count - 1) {
                    let d = Self.pointToSegmentSquaredDistance(target, trace[i], trace[i + 1])
                    if d < best { best = d }
                }
                return Self.softSquared(best, deadZone: 0.18, cap: 3.0)
            }
        }

        let sampleCount = samples.count
        var dtwPrev = Array(repeating: Double.infinity, count: sampleCount)
        var dtwCurr = Array(repeating: Double.infinity, count: sampleCount)

        let useContext = context != nil && contextModel.isLoaded
        // A longer lift-off flick can put the last key beyond both
        // endpoint searches. Admit at most one more bucket per start.
        if let likely = gesture?.likelyEnd, likely < alphaCount, !ends.contains(likely) { ends.append(likely) }
        // Vietnamese tone and vowel variants can fill a shortlist with only
        // a few distinct paths. Keep alternatives until context is available.
        let tonal = lexicon.language == .vietnamese && gesture != nil
        let shortlistSize = isEnglish ? (modeledEnglish ? 18 : 14) : (tonal ? 40 : 22)
        let poolLimit = (useContext || gesture != nil) ? shortlistSize : 3
        let margin: Double
        if gesture != nil {
            margin = isEnglish ? 3.0 : (tonal ? 4.0 : 3.2)
        } else if let context, useContext {
            let bounds = contextModel.swipeCostBounds(in: context)
            margin = bounds.maxBonus + bounds.maxPenalty + 0.01
        } else {
            margin = 0
        }
        let roughScale = isEnglish ? 0.18 : 0.20
        var best = [Candidate]()
        best.reserveCapacity(poolLimit + 1)
        var ideal = [Point]()
        var template = [Point]()
        var templateShape = [Point]()
        ideal.reserveCapacity(24)
        template.reserveCapacity(sampleCount)
        templateShape.reserveCapacity(sampleCount)

        let lexiconEntries = lexicon.entries
        let lexiconKeyBytes = lexicon.keyBytes
        var poolChanged = false

        func endpointCost(_ start: Double, _ finish: Double) -> Double {
            gesture != nil ? 0.55 * start + 0.30 * finish : 0.55 * (start + finish)
        }

        func scoreCandidate(prior: Double, keyCount: Int, keyAt: (Int) -> UInt8, word: () -> String,
                            endOverrideCode: Int? = nil) {
            let rough = roughScale * (gesture?.roughCost(count: keyCount, keyAt: keyAt) ?? 0)
            var bestScore = gesture != nil ? 5.0 : (isEnglish ? 3.05 : 3.45)
            if best.count == poolLimit { bestScore = min(bestScore, best[poolLimit - 1].score - rough) }
            if best.count >= 3 {
                bestScore = min(bestScore, best[2].score + margin - rough)
            }
            guard prior < bestScore else { return }
            var variants = 1
            var variant = 0
            var matches = false
            repeat {
                ideal.removeAll(keepingCapacity: true)
                var bit = 1
                var distance = 0.0, miss = 0.0
                for keyIdx in 0..<keyCount {
                    let rawCode = Int(keyAt(keyIdx))
                    let code = (keyIdx == keyCount - 1 ? (endOverrideCode ?? rawCode) : rawCode)
                    guard code < centers.count else { break }
                    let locations = centers[code]
                    guard !locations.isEmpty else { break }
                    let side = locations.count > 1 && variant & bit != 0 ? 1 : 0
                    let point = locations[side]
                    if !ideal.isEmpty && ideal.count < keyCount - 1 {
                        miss += misses[code][side]
                    }
                    if locations.count > 1 { bit <<= 1 }
                    if let previous = ideal.last {
                        distance += point.squaredDistance(previous).squareRoot()
                    }
                    ideal.append(point)
                }
                variants = min(bit, 16)
                variant += 1
                guard ideal.count == keyCount,
                      distance < 2.3 * length + 1.6, length < 2.0 * distance + 1.6 else { continue }
                let startError = Self.softSquared(origin.squaredDistance(ideal[0]), deadZone: 0.08, cap: 3.5)
                let endError = Self.softSquared(end.squaredDistance(ideal[ideal.count - 1]), deadZone: 0.08, cap: 3.5)
                let interiorCount = max(1, keyCount - 2)
                let missTerm = keyCount > 2 ? (gesture != nil ? 0.55 : 1.10) * miss / Double(interiorCount) : 0.0

                let mismatch = abs(distance - length) / max(distance, length)
                let excessLength = max(0.0, length - distance - 0.6) / max(distance, length)
                let baseFull = prior + missTerm + endpointCost(startError, endError)
                    + 0.65 * mismatch * mismatch + 1.15 * excessLength

                var baseHook = Double.infinity
                if let hook, let hookEnd = hook.trace.last {
                    let hookEndErr = Self.softSquared(hookEnd.squaredDistance(ideal[ideal.count - 1]), deadZone: 0.08, cap: 3.5)
                    if hookEndErr + 0.08 < endError {
                        let hookMismatch = abs(distance - hook.length) / max(distance, hook.length)
                        let hookExcess = max(0.0, hook.length - distance - 0.6) / max(distance, hook.length)
                        baseHook = prior + missTerm + endpointCost(startError, hookEndErr)
                            + 0.65 * hookMismatch * hookMismatch + 1.15 * hookExcess + 0.10
                    }
                }

                guard min(baseFull, baseHook) < bestScore else { continue }
                Self.sample(ideal, length: distance, into: &template)
                Self.normalizeShape(template, into: &templateShape)

                if baseFull < bestScore,
                   let dtw = Self.runDTW(samples, sampleShape, template, templateShape,
                                         budget: (bestScore - baseFull) * Double(sampleCount),
                                         prevRow: &dtwPrev, currRow: &dtwCurr) {
                    let total = baseFull + dtw
                    if total < bestScore {
                        matches = true
                        bestScore = total
                    }
                }
                if baseHook < bestScore,
                   let dtw = Self.runDTW(hookSamples, hookSampleShape, template, templateShape,
                                         budget: (bestScore - baseHook) * Double(sampleCount),
                                         prevRow: &dtwPrev, currRow: &dtwCurr) {
                    let total = baseHook + dtw
                    if total < bestScore {
                        matches = true
                        bestScore = total
                    }
                }
            } while variant < variants
            if matches {
                poolChanged = true
                let candidateWord = word()
                var penalty = 0.0
                if endpointWeight > 0 {
                    // Use whichever copy of a duplicated split key is closest.
                    let start = centers[Int(keyAt(0))].reduce(1.5) { min($0, origin.squaredDistance($1)) }
                    let finish = centers[Int(keyAt(keyCount - 1))].reduce(1.5) { min($0, end.squaredDistance($1)) }
                    penalty = endpointWeight * (1.45 * start + 0.70 * finish)
                }
                let candidate = Candidate(word: candidateWord, score: bestScore + rough,
                                          geometry: bestScore, error: bestScore - prior,
                                          lastKeyOverride: endOverrideCode.map(UInt8.init),
                                          endpointPenalty: penalty)
                let lowerCandidate = lexicon.language.lowercased(candidateWord)
                if let existing = best.firstIndex(where: { lexicon.language.lowercased($0.word) == lowerCandidate }) {
                    if candidate.score < best[existing].score {
                        best[existing] = candidate
                    }
                } else {
                    best.append(candidate)
                }
                best.sort { $0.score < $1.score }
                if best.count > poolLimit { best.removeLast() }
            }
        }

        func scoreBucket(_ bucket: Int) {
            for idx in lexicon.bucketOffsets[bucket]..<lexicon.bucketOffsets[bucket + 1] {
                let entry = lexiconEntries[idx]
                let keyStart = Int(entry.keyOffset)
                scoreCandidate(prior: Double(entry.prior), keyCount: Int(entry.keyCount), keyAt: { offset in
                    lexiconKeyBytes[keyStart + offset]
                }, word: {
                    lexicon.word(atOffset: entry.wordOffset, length: entry.wordLength)
                })
            }
        }

        for start in starts where start < alphaCount {
            for finish in ends where finish < alphaCount {
                let bucketIndex = start * alphaCount + finish
                scoreBucket(bucketIndex)
                if let extraEntries = extraBuckets[bucketIndex] {
                    for entry in extraEntries {
                        scoreCandidate(prior: entry.prior, keyCount: entry.keys.count, keyAt: { offset in
                            entry.keys[offset]
                        }, word: {
                            entry.word
                        })
                    }
                }
            }
        }
        // Hebrew final-letter fallback: if a user ends a swipe on a regular letter (מ, נ, כ, פ, צ)
        // where almost no Hebrew words end, also score words ending in its final form (ם, ן, ך, ף, ץ)
        // with a soft penalty so swiping "שלום" toward מ still rescues the intended word.
        if lexicon.language == .hebrew {
            // A wider lift-off search can include both forms even when the
            // user landed directly on the regular letter.
            let nearestEnd = closestKey(end)
            let pairs: [(Character, Character)] = [("מ", "ם"), ("נ", "ן"), ("כ", "ך"), ("פ", "ף"), ("צ", "ץ")]
            for (regChar, finChar) in pairs {
                guard let regIdx = alphabet.keyIndex(for: regChar),
                      let finIdx = alphabet.keyIndex(for: finChar),
                      ends.contains(regIdx),
                      !ends.contains(finIdx) || nearestEnd == regIdx else { continue }
                for start in starts where start < alphaCount {
                    let bucketIndex = start * alphaCount + finIdx
                    let baseStart = lexicon.bucketOffsets[bucketIndex]
                    let baseEnd = lexicon.bucketOffsets[bucketIndex + 1]
                    for idx in baseStart..<baseEnd {
                        let entry = lexiconEntries[idx]
                        let keyStart = Int(entry.keyOffset)
                        scoreCandidate(
                            prior: Double(entry.prior) + 0.50,
                            keyCount: Int(entry.keyCount),
                            keyAt: { offset in
                                let code = lexiconKeyBytes[keyStart + offset]
                                return offset == Int(entry.keyCount) - 1 ? UInt8(regIdx) : code
                            },
                            word: { lexicon.word(atOffset: entry.wordOffset, length: entry.wordLength) },
                            endOverrideCode: regIdx
                        )
                    }
                }
            }
        }
        var rerankCache = RerankCache()
        func winners() -> [String] {
            // Apply the same cutoff to early entries as to later ones.
            if gesture != nil, best.count > 3 {
                let cutoff = best[2].score + margin
                best.removeAll { $0.score > cutoff }
            }
            return rerank(best, gesture: gesture, movement: movement, lexicon: lexicon, isSplit: isSplit,
                          context: useContext ? context : nil, before: before,
                          contextModel: contextModel, cache: &rerankCache)
        }

        // Protect close template matches and short or common winners before
        // a rare neighbor can crowd them out of the shortlist.
        let primary = winners()
        let supplement = alphaCount * alphaCount
        guard modeledEnglish, lexicon.bucketOffsets[supplement] < lexiconEntries.count,
              !best.contains(where: { $0.error < Self.closeFit }) else { return primary }
        if let word = primary.first,
           word.count <= 3 || (lexicon.commonWords[word.lowercased()] ?? .max) < 2_000 { return primary }
        poolChanged = false
        for start in starts where start < alphaCount {
            for finish in ends where finish < alphaCount {
                scoreBucket(supplement + start * alphaCount + finish)
            }
        }
        return poolChanged ? winners() : primary
    }

    private struct RerankCache {
        struct AlignmentKey: Hashable {
            let word: String
            let lastKeyOverride: UInt8?
        }

        var alignmentCosts = [AlignmentKey: Double]()
        var pathCosts = [[UInt8]: Double]()
        var prediction: EnglishPredictor.Prediction?
    }

    private func multilingualPathCost(_ item: Candidate, gesture: SwipeModel.Prediction, weight: Double,
                                      movement: Motion, isSplit: Bool, cache: inout RerankCache) -> Double {
        // Accents and tones share an alignment. Each spelling keeps its own prior and context score.
        var keys = alphabet.swipeKeys(for: item.word)
        guard !keys.isEmpty else { return 0 }
        if let ending = item.lastKeyOverride { keys[keys.count - 1] = ending }
        if let cached = cache.pathCosts[keys] { return cached }

        func distance(_ point: Point, to key: UInt8) -> Double {
            physicalCenters[Int(key)].reduce(3.5) { min($0, point.squaredDistance($1)) }
        }
        let start = distance(movement.start, to: keys[0])
        let finish = distance(movement.finish, to: keys[keys.count - 1])
        // Split alignments lose timing and position information in the gap.
        // Use the original endpoints and a bounded penalty for missed turns.
        let mismatch = movement.keyCount.map { min(2, abs(keys.count - $0)) } ?? 0
        let keyBonus = isSplit && movement.keyCount == nil ? 0 : 2.0
        let alignment = gesture.cost(for: item.word, alphabet: alphabet,
                                     lastKeyOverride: item.lastKeyOverride, keyBonus: keyBonus)
        let cost = 0.25 * alignment + (isSplit ? 0.9 : 0.6) * min(1.5, start + 0.7 * finish)
            + (isSplit ? 0.75 : 0.5) * Double(mismatch)
        // Preserve a deliberate visit to every key even when closing the
        // gap distorts the template or makes another word look collinear.
        let worst = keys.dropFirst().dropLast().reduce(max(start, finish)) {
            max($0, movement.nearestSample[Int($1)])
        }
        let adjusted = weight * cost - 1.5 * max(0, 1 - worst / 0.05)
        cache.pathCosts[keys] = adjusted
        return adjusted
    }

    private func rerank(_ pool: [Candidate], gesture: SwipeModel.Prediction?, movement: Motion?,
                        lexicon: SwipeLexicon, isSplit: Bool, context: SurroundingContext?, before: String?,
                        contextModel: ContextLanguageModel, cache: inout RerankCache) -> [String] {
        guard pool.count > 1 else { return pool.map(\.word) }
        let isEnglish = lexicon.language == .english
        // A deliberate stroke through the key centers is stronger evidence
        // than inferred turns. Fade in the learned scores as the best fit
        // gets worse. Exclude word frequency when measuring that fit.
        let minError = pool.reduce(Double.infinity) { min($0, $1.error) }
        let weight = gesture == nil ? 0 : min(1, minError / Self.closeFit)
        // When even the best template is a poor match, trust the learned
        // alignment more. Discount geometric error only, never the word prior.
        let motionDiscount = movement?.keyCount == nil ? 0 : (isSplit ? 0.5 : 0.25)
        let discount = (isEnglish ? 0.65 : motionDiscount) * min(1, 2.5 * max(0, minError - Self.closeFit))
        let contextWeight = gesture == nil ? 1.0 : (isEnglish ? 0.9 : (isSplit ? 2.0 : 1.8))
        // Without surrounding text, use the predictor's stored frequencies.
        // This needs neither host text nor a forward pass.
        let frequencies = context == nil ? lexicon.predictor?.unconditioned : nil
        var ranked = pool
        for i in ranked.indices {
            let item = pool[i]
            let contextCost = context.map { contextModel.swipeCostAdjustment(for: item.word, in: $0) } ?? 0
            var score = item.geometry + contextWeight * contextCost
            if let gesture, let movement {
                score -= discount * item.error
                score -= 2.0 * max(0, 1 - item.error / Self.closeFit)
                if let evidence = frequencies?.logProbabilities(for: lexicon.language.lowercased(item.word)) {
                    // Fade the second frequency prior faster than the alignment
                    // on precise strokes, which already carry the lexicon prior.
                    score -= 0.25 * weight * weight * min(9, max(0, 12 + evidence.prior))
                }
                // On identical tonal paths give the vocabulary prior more
                // influence alongside the sentence predictor.
                if lexicon.language == .vietnamese { score += item.geometry - item.error }
                score += multilingualPathCost(item, gesture: gesture, weight: weight,
                                              movement: movement, isSplit: isSplit, cache: &cache)
            } else if let gesture {
                score -= discount * item.error
                score -= 0.5 * max(0, 1 - item.error / Self.closeFit)
                // Preserve deliberate center-to-center strokes through rare words.
                score -= max(0, 1 - item.error / 0.001)
                if let evidence = frequencies?.logProbabilities(for: item.word.lowercased()) {
                    score -= 0.16 * weight * min(9, max(0, 12 + evidence.prior))
                }
                let keyBonus = 2.0
                let gestureWeight = 0.205 * (0.15 + 0.85 * weight)
                let alignmentKey = RerankCache.AlignmentKey(word: item.word, lastKeyOverride: item.lastKeyOverride)
                let alignmentCost: Double
                if let cached = cache.alignmentCosts[alignmentKey] {
                    alignmentCost = cached
                } else {
                    alignmentCost = gesture.cost(
                        for: item.word,
                        alphabet: lexicon.alphabet,
                        lastKeyOverride: item.lastKeyOverride,
                        keyBonus: keyBonus
                    )
                    cache.alignmentCosts[alignmentKey] = alignmentCost
                }
                score += gestureWeight * alignmentCost + weight * item.endpointPenalty
            }
            ranked[i].score = score
        }
        func order(_ lhs: Candidate, _ rhs: Candidate) -> Bool {
            if lhs.score != rhs.score { return lhs.score < rhs.score }
            return lhs.geometry < rhs.geometry
        }
        ranked.sort(by: order)

        // Only run the word predictor when it could change the winner.
        // Leave two-sided edits to the phrase model. Even an exact path can have
        // several spellings (to/too, its/it's, accents and tones).
        let predictorWeight = lexicon.language == .vietnamese ? 0.20 : 0.30
        let scale: Double
        if isEnglish {
            // The sentence-opening prediction has no left context to break a tie.
            scale = gesture == nil ? 0 : (context?.previous1 == nil ? 0.08 * weight : 0.14)
        } else {
            scale = max(0.16, predictorWeight * weight)
        }
        if ranked[1].score - ranked[0].score < 9 * scale,
           let context, context.next1 == nil,
           before != nil || (!context.afterClauseBreak && (context.previous1 != nil || context.atSentenceStart)),
           let predictor = lexicon.predictor {
            let prediction: EnglishPredictor.Prediction
            if let cached = cache.prediction {
                prediction = cached
            } else {
                let history = before.map { EnglishPredictor.history(in: $0, language: lexicon.language) }
                    ?? [context.previous2, context.previous1].compactMap { $0 }
                prediction = predictor.predict(history: history)
                cache.prediction = prediction
            }
            for i in ranked.indices {
                let word = lexicon.language.lowercased(ranked[i].word)
                if let evidence = prediction.logProbabilities(for: word) {
                    // The lexicon already rewards frequent spellings. Discount
                    // that part of the predictor even mid-sentence in English.
                    let overlap: Double
                    if isEnglish {
                        overlap = context.previous1 == nil ? 0 : 0.35 * max(0, 12 + evidence.prior)
                    } else {
                        overlap = context.atSentenceStart ? 0.35 * max(0, 11 + evidence.prior) : 0
                    }
                    ranked[i].score -= scale * min(9, max(0, 12 + evidence.context - overlap))
                }
            }
            ranked.sort(by: order)
        }
        return ranked.prefix(3).map(\.word)
    }
}
