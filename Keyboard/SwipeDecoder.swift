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

        func probability(for letter: Character) -> Double {
            guard let ascii = letter.asciiValue else { return 0 }
            let lower = ascii | 32
            guard (97...122).contains(lower) else { return 0 }
            return letterProbabilities[Int(lower - 97)]
        }
    }

    struct CompactEntry: Sendable {
        let wordOffset: UInt32
        let wordLength: UInt8
        let keyCount: UInt8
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
        private var loaded: SwipeLexicon?
        private var restoreToken: UUID?

        var current: SwipeLexicon {
            lock.withLock {
                if let loaded { return loaded }
                let resource = Bundle(for: SwipeResources.self).url(forResource: "English", withExtension: "txt")
                let lexicon: SwipeLexicon
                if let resource, let data = try? Data(contentsOf: resource, options: .mappedIfSafe) {
                    lexicon = SwipeLexicon(utf8Data: data, predictor: EnglishPredictor.load(), swipeModel: SwipeModel.load())
                } else {
                    assertionFailure("Missing swipe vocabulary")
                    lexicon = SwipeLexicon("")
                }
                loaded = lexicon
                return lexicon
            }
        }

        var isLoaded: Bool {
            guard lock.try() else { return false }
            defer { lock.unlock() }
            return loaded != nil
        }

        var needsWarmup: Bool {
            guard lock.try() else { return true }
            defer { lock.unlock() }
            return loaded == nil || restoreToken != nil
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
        func warmUp() {
            _ = current
            guard !Task.isCancelled, let token = lock.withLock({ restoreToken }) else { return }
            let predictor = EnglishPredictor.load()
            let swipeModel = SwipeModel.load()
            lock.withLock {
                guard !Task.isCancelled, restoreToken == token else { return }
                loaded?.predictor = predictor
                loaded?.swipeModel = swipeModel
                restoreToken = nil
            }
        }

        func clear() {
            lock.withLock {
                loaded = nil
                restoreToken = nil
            }
        }
    }

    private static let cache = Cache()
    static var isLoaded: Bool { cache.isLoaded }
    static var shared: SwipeLexicon { cache.current }
    static func clearCache() { cache.clear() }
    static var needsWarmup: Bool { cache.needsWarmup }
    static func warmUp() { cache.warmUp() }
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
        "english": "English", "america": "America",
        "american": "American", "americans": "Americans"
    ]

    // Clean memory-mapped UTF-8 backing data plus flat index tables avoid ~46k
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
        var result = Array(repeating: [Entry](), count: 26 * 26)
        for bucket in 0..<(26 * 26) {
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
            result[bucket] = list
        }
        return result
    }

    // Share the most frequent spellings with tap correction and completions. No history
    // from the host text field is stored in the lexicon.
    private(set) var commonWords = [String: Int]()
    // Both optional models share the lexicon cache so memory pressure
    // can release them without dropping the essential word indexes.
    private(set) var predictor: EnglishPredictor?
    private(set) var swipeModel: SwipeModel?
    private let completionEntries: [CompletionEntry]
    private let completionOffsets: [Int]
    // Only ranks below UInt16.max are eligible for the typo index.
    // Store the postings for the 26³ three-letter keys in one array.
    private let typoOffsets: [UInt32]
    private let typoStarts: [UInt16]

    private let prefixEntries: [PrefixEntry]
    private let initialPrediction: PrefixPrediction
    private let bigramPredictions: [PrefixPrediction]

    init(_ text: String) {
        self.init(utf8Data: Data(text.utf8))
    }

    init(utf8Data data: Data, predictor: EnglishPredictor? = nil, swipeModel: SwipeModel? = nil) {
        self.swipeModel = swipeModel
        self.predictor = predictor
        // Both passes must agree on eligibility. Extend only the completion
        // index for rarer words in the model, leaving swipe priors unchanged.
        func includeCompletion(_ lower: String, rank: Int) -> Bool {
            (rank < 15_000 || (rank < Int(UInt16.max) && predictor?.recognizes(lower) == true))
                && !Self.excludedCompletions.contains(lower)
        }
        let bucketCount = 26 * 26
        var bucketCounts = Array(repeating: 0, count: bucketCount)
        var completionCounts = Array(repeating: 0, count: 26)
        var typoOffsets = [UInt32](repeating: 0, count: 26 * 26 * 26 + 1)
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
                let lowerWord = String(decoding: slice, as: UTF8.self).lowercased()
                if Self.excludedTokens.contains(lowerWord) { return }
                if rank < 12_000 { commonCount += 1 }
                if includeCompletion(lowerWord, rank: rank),
                   let firstByte = lowerWord.utf8.first, (97...122).contains(firstByte) {
                    completionCounts[Int(firstByte - 97)] += 1
                    let bare = Self.withoutApostrophes(lowerWord)
                    if bare.utf8.count > 4 {
                        for key in Self.typoStartKeys(bare) { typoOffsets[key + 1] += 1 }
                    }
                }
                if rank < 20_000 {
                    var hasLetter = false
                    for byte in slice {
                        let lower = byte | 32
                        if (97...122).contains(lower) {
                            hasLetter = true
                            break
                        }
                    }
                    if hasLetter { prefixRawCount += 1 }
                }
                dedupKeys.removeAll(keepingCapacity: true)
                for byte in slice {
                    let lower = byte | 32
                    guard (97...122).contains(lower), dedupKeys.last != lower - 97 else { continue }
                    dedupKeys.append(lower - 97)
                }
                guard dedupKeys.count >= 2, dedupKeys.count <= Int(UInt8.max),
                      let start = dedupKeys.first, let end = dedupKeys.last else { return }
                bucketCounts[Int(start) * 26 + Int(end)] += 1
                totalEntries += 1
                totalKeyBytes += dedupKeys.count
            }
        }

        var bucketOffsets = Array(repeating: 0, count: bucketCount + 1)
        for i in 0..<bucketCount { bucketOffsets[i + 1] = bucketOffsets[i] + bucketCounts[i] }
        var bucketWriteCursor = bucketOffsets

        var completionOffsets = Array(repeating: 0, count: 27)
        for i in 0..<26 { completionOffsets[i + 1] = completionOffsets[i] + completionCounts[i] }
        var completionWriteCursor = completionOffsets

        let placeholderEntry = CompactEntry(wordOffset: 0, wordLength: 0, keyCount: 0, keyOffset: 0, prior: 0)
        var entries = Array(repeating: placeholderEntry, count: totalEntries)
        var keyBytes = [UInt8]()
        keyBytes.reserveCapacity(totalKeyBytes)

        var completionEntries = Array(repeating: CompletionEntry(wordOffset: 0, wordLength: 0, rank: 0, letters: 0),
                                      count: completionOffsets[26])
        var commonWords = [String: Int](minimumCapacity: commonCount)

        var rawPrefixEntries = [PrefixEntry]()
        rawPrefixEntries.reserveCapacity(prefixRawCount)
        var initialCounts = Array(repeating: 0.0, count: 26)
        var initialTotal = 0.0
        var bigramCounts = Array(repeating: Array(repeating: 0.0, count: 26), count: 26)
        var bigramTotals = Array(repeating: 0.0, count: 26)

        for i in 1..<typoOffsets.count { typoOffsets[i] += typoOffsets[i - 1] }
        var typoWriteCursor = typoOffsets
        var typoStarts = [UInt16](repeating: 0, count: Int(typoOffsets.last!))

        // Pass 2: populate compact flat tables directly.
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var cleanBytes = [UInt8]()
            cleanBytes.reserveCapacity(32)
            var dedupKeys = [UInt8]()
            dedupKeys.reserveCapacity(32)
            forEachLine(in: bytes) { rank, lineStart, slice in
                guard slice.count <= Int(UInt8.max) else { return }
                let lowerWord = String(decoding: slice, as: UTF8.self).lowercased()
                if Self.excludedTokens.contains(lowerWord) { return }
                if rank < 12_000 { commonWords[lowerWord] = rank }
                if includeCompletion(lowerWord, rank: rank),
                   let firstByte = lowerWord.utf8.first, (97...122).contains(firstByte) {
                    let letterIdx = Int(firstByte - 97)
                    let dst = completionWriteCursor[letterIdx]
                    completionEntries[dst] = CompletionEntry(wordOffset: UInt32(lineStart),
                                                             wordLength: UInt8(slice.count),
                                                             rank: UInt16(rank),
                                                             letters: Self.letterMask(lowerWord))
                    completionWriteCursor[letterIdx] = dst + 1
                    let bare = Self.withoutApostrophes(lowerWord)
                    if bare.utf8.count > 4 {
                        for key in Self.typoStartKeys(bare) {
                            // A posting can span multiple initial letters.
                            // All eligible ranks fit in UInt16.
                            typoStarts[Int(typoWriteCursor[key])] = UInt16(dst)
                            typoWriteCursor[key] += 1
                        }
                    }
                }
                if rank < 20_000 {
                    cleanBytes.removeAll(keepingCapacity: true)
                    for byte in slice {
                        let lower = byte | 32
                        if (97...122).contains(lower) {
                            cleanBytes.append(lower)
                        }
                    }
                    if !cleanBytes.isEmpty {
                        let clean = String(decoding: cleanBytes, as: UTF8.self)
                        let weight = 1.0 / pow(Double(rank + 20), 0.85)
                        rawPrefixEntries.append(PrefixEntry(word: clean, weight: Float(weight)))
                        let first = Int(cleanBytes[0] - 97)
                        initialCounts[first] += weight
                        initialTotal += weight
                        if cleanBytes.count >= 2 {
                            for i in 0..<(cleanBytes.count - 1) {
                                let a = Int(cleanBytes[i] - 97)
                                let b = Int(cleanBytes[i + 1] - 97)
                                bigramCounts[a][b] += weight
                                bigramTotals[a] += weight
                            }
                        }
                    }
                }
                dedupKeys.removeAll(keepingCapacity: true)
                for byte in slice {
                    let lower = byte | 32
                    guard (97...122).contains(lower), dedupKeys.last != lower - 97 else { continue }
                    dedupKeys.append(lower - 97)
                }
                guard dedupKeys.count >= 2, dedupKeys.count <= Int(UInt8.max),
                      let start = dedupKeys.first, let end = dedupKeys.last else { return }
                // Keep the slope gentle across everyday words so geometry decides between common
                // neighbors ("the"/"there", "is"/"its", "people"/"purple"), with a steeper tail
                // so rare subtitle tokens ("ita", "yiu", "thr") don't beat everyday words.
                var prior = 0.08 * log(Double(rank + 180) / 180.0)
                let tailStart = dedupKeys.count <= 3 ? 4_500 : 6_000
                if rank >= tailStart {
                    let tail = log(Double(rank) / Double(tailStart))
                    prior += (dedupKeys.count <= 3 ? 0.42 : 0.18) * tail
                }
                let keyOffset = UInt32(keyBytes.count)
                keyBytes.append(contentsOf: dedupKeys)
                let bucket = Int(start) * 26 + Int(end)
                let dst = bucketWriteCursor[bucket]
                entries[dst] = CompactEntry(wordOffset: UInt32(lineStart),
                                            wordLength: UInt8(slice.count),
                                            keyCount: UInt8(dedupKeys.count),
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
        self.completionEntries = completionEntries
        self.completionOffsets = completionOffsets
        self.typoOffsets = typoOffsets
        self.typoStarts = typoStarts
        self.prefixEntries = rawPrefixEntries

        if initialTotal > 0 {
            initialPrediction = PrefixPrediction(
                letterProbabilities: initialCounts.map { $0 / initialTotal },
                endOfWordProbability: 0
            )
        } else {
            initialPrediction = PrefixPrediction(letterProbabilities: Array(repeating: 0, count: 26), endOfWordProbability: 0)
        }
        bigramPredictions = (0..<26).map { i in
            let total = bigramTotals[i]
            if total > 0 {
                return PrefixPrediction(letterProbabilities: bigramCounts[i].map { $0 / total }, endOfWordProbability: 0)
            }
            return PrefixPrediction(letterProbabilities: Array(repeating: 0, count: 26), endOfWordProbability: 0)
        }
    }

    /// Predicts next-letter and end-of-word probabilities for the lowercase ASCII prefix being typed.
    func nextKeyPrediction(for prefix: String) -> PrefixPrediction {
        var cleanBytes = [UInt8]()
        cleanBytes.reserveCapacity(prefix.utf8.count)
        for byte in prefix.utf8 {
            let lower = byte | 32
            if (97...122).contains(lower) { cleanBytes.append(lower) }
        }
        guard !cleanBytes.isEmpty else { return initialPrediction }
        let clean = String(decoding: cleanBytes, as: UTF8.self)
        let prefixLength = cleanBytes.count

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

        var counts = Array(repeating: 0.0, count: 26)
        var endWeight = 0.0
        var total = 0.0
        var index = lo
        while index < prefixEntries.count {
            let entry = prefixEntries[index]
            let utf8 = entry.word.utf8
            guard entry.word.hasPrefix(clean) else { break }
            let weight = Double(entry.weight)
            total += weight
            if utf8.count == prefixLength {
                endWeight += weight
            } else {
                let nextByte = utf8[utf8.index(utf8.startIndex, offsetBy: prefixLength)]
                if (97...122).contains(nextByte) {
                    counts[Int(nextByte - 97)] += weight
                }
            }
            index += 1
        }

        if total > 0 {
            return PrefixPrediction(
                letterProbabilities: counts.map { $0 / total },
                endOfWordProbability: endWeight / total
            )
        }
        // Prefix not found (likely already contains a typo): fall back to English character bigrams.
        if let last = cleanBytes.last {
            return bigramPredictions[Int(last - 97)]
        }
        return initialPrediction
    }

    /// Blends unigram prefix letter probabilities with contextual next-word and prefix predictions
    /// from the surrounding sentence so border taps favor contextually expected keys.
    func nextKeyPrediction(for prefix: String, in context: SurroundingContext?,
                           contextModel: ContextLanguageModel = .shared) -> PrefixPrediction {
        let base = nextKeyPrediction(for: prefix)
        guard let context, contextModel.isLoaded, context.hasNeighborWords else { return base }

        let normalized = prefix.replacingOccurrences(of: "’", with: "'")
        var lookupBytes = [UInt8]()
        lookupBytes.reserveCapacity(normalized.utf8.count)
        var letterCount = 0
        for byte in normalized.utf8 {
            if byte == 39 { // '\''
                lookupBytes.append(byte)
            } else {
                let lower = byte | 32
                if (97...122).contains(lower) {
                    lookupBytes.append(lower)
                    letterCount += 1
                }
            }
        }

        var contextCounts = Array(repeating: 0.0, count: 26)
        var contextTotal = 0.0

        if letterCount == 0 {
            let predictions = contextModel.nextWordPredictions(in: context, limit: 12)
            for (rank, word) in predictions.enumerated() {
                let firstByte = word.utf8.first.map { $0 | 32 } ?? 0
                guard (97...122).contains(firstByte) else { continue }
                let weight = 1.0 / Double(rank + 1)
                contextCounts[Int(firstByte - 97)] += weight
                contextTotal += weight
            }
            guard contextTotal > 0 else { return base }
            let blended = (0..<26).map { i in
                0.55 * base.letterProbabilities[i] + 0.45 * (contextCounts[i] / contextTotal)
            }
            return PrefixPrediction(letterProbabilities: blended, endOfWordProbability: base.endOfWordProbability)
        }

        let lookup = String(decoding: lookupBytes, as: UTF8.self)
        let prefixLength = lookupBytes.count
        let matches = contextModel.prefixPredictions(for: lookup, in: context, limit: 10)
        for item in matches {
            let lower = Self.lexicalKey(item.word)
            let utf8 = lower.utf8
            guard utf8.count > prefixLength else { continue }
            var idx = utf8.index(utf8.startIndex, offsetBy: prefixLength)
            while idx < utf8.endIndex && utf8[idx] == 39 {
                idx = utf8.index(after: idx)
            }
            guard idx < utf8.endIndex else { continue }
            let nextByte = utf8[idx]
            guard (97...122).contains(nextByte) else { continue }
            let weight = exp(min(item.fit, 10.0) * 0.45)
            contextCounts[Int(nextByte - 97)] += weight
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
                    endOfWordProbability: endProb
                )
            }
            return PrefixPrediction(letterProbabilities: base.letterProbabilities, endOfWordProbability: endProb)
        }
        let blended = (0..<26).map { i -> Double in
            let baseNorm = baseLetterSum > 0 ? base.letterProbabilities[i] / baseLetterSum : 0
            let contextNorm = contextCounts[i] / contextTotal
            return remainingMass * (0.50 * baseNorm + 0.50 * contextNorm)
        }
        return PrefixPrediction(letterProbabilities: blended, endOfWordProbability: endProb)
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
        let bytes = Array(lower.utf8)
        guard bytes.count >= (exact ? 2 : 4), let first = bytes.first, let last = bytes.last,
              bytes.allSatisfy({ (97...122).contains($0) }) else { return [] }
        let firstBucket = Int(first - 97) * 26
        let bucket = firstBucket + Int(last - 97)
        let start = bucketOffsets[exact ? bucket : firstBucket]
        let end = bucketOffsets[exact ? bucket + 1 : firstBucket + 26]
        var matches = [CompactEntry]()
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

    // The first/last index includes spellings beyond commonWords.
    func containsSpelling(_ lower: String) -> Bool {
        !matchingEntries(lower, exact: true).isEmpty
    }

    func longerSpellings(for prefix: String) -> [String] {
        // Byte offset is frequency order in English.txt.
        let ordered = matchingEntries(prefix, exact: false).sorted { $0.wordOffset < $1.wordOffset }
        return ordered.prefix(6).compactMap {
            let lower = word(atOffset: $0.wordOffset, length: $0.wordLength).lowercased()
            return Self.isExcludedCompletion(lower) ? nil : Self.displayWord(lower)
        }
    }

    // Two bits per letter encode presence and repetition. One edit can
    // add or remove at most one bit in each direction. The mask only
    // rules words out. The caller still verifies the actual spelling.
    private static func letterMask(_ word: String) -> UInt64 {
        var seen: UInt64 = 0, repeats: UInt64 = 0
        for byte in word.utf8 {
            guard (97...122).contains(byte) else { return 0 }
            let bit = UInt64(1) << (byte - 97)
            repeats |= seen & bit
            seen |= bit
        }
        return seen | (repeats << 26)
    }

    func forEachSimilarSpelling(to typed: String, visit: (String) -> Void) {
        let mask = Self.letterMask(typed)
        guard mask != 0 else { return }
        let n = typed.utf8.count
        for entry in completionEntries where entry.rank < 12_000 && entry.letters != 0 {
            let length = Int(entry.wordLength)
            guard length >= 5, abs(length - n) <= 2,
                  (entry.letters & ~mask).nonzeroBitCount <= min(2, 2 + length - n),
                  (mask & ~entry.letters).nonzeroBitCount <= min(2, 2 + n - length) else { continue }
            visit(word(atOffset: entry.wordOffset, length: entry.wordLength).lowercased())
        }
    }

    /// Every spelling with one letter near each tap. `costs` holds 26 values
    /// per tap. Apostrophes don't use a tap. The first/last-letter index rules
    /// out most of the vocabulary before any spelling is read.
    func forEachSpelling(nearTaps costs: [Float], limit: Float,
                         visit: (_ word: String, _ rank: Int, _ cost: Double) -> Void) {
        let count = costs.count / 26
        guard count > 1 else { return }
        utf8Data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            costs.withUnsafeBufferPointer { costs in
                for first in 0..<26 where costs[first] <= limit {
                    for last in 0..<26 where costs[first] + costs[(count - 1) * 26 + last] <= limit {
                        search: for index in bucketOffsets[first * 26 + last]..<bucketOffsets[first * 26 + last + 1] {
                            let entry = entries[index]
                            let length = Int(entry.wordLength)
                            guard length == count || length == count + 1 else { continue }
                            var total: Float = 0
                            var tap = 0
                            for position in 0..<length {
                                let byte = bytes[Int(entry.wordOffset) + position]
                                if byte == 39 { continue }
                                let letter = Int(byte | 32) - 97
                                guard tap < count, (0..<26).contains(letter) else { continue search }
                                total += costs[tap * 26 + letter]
                                guard total <= limit else { continue search }
                                tap += 1
                            }
                            guard tap == count else { continue }
                            let word = word(atOffset: entry.wordOffset, length: entry.wordLength).lowercased()
                            // Byte offset follows frequency. Lines average eight bytes.
                            visit(word, commonWords[word] ?? max(12_000, Int(entry.wordOffset) / 8), Double(total))
                        }
                    }
                }
            }
        }
    }

    // One slip anywhere in the first four letters preserves at least
    // three in order. A dropped tap can also leave just those three.
    private static func typoStartKeys(_ bare: String) -> [Int] {
        let bytes = Array(bare.utf8.prefix(4))
        guard bytes.count >= 3, bytes.allSatisfy({ (97...122).contains($0) }) else { return [] }
        func key(_ i: Int, _ j: Int, _ k: Int) -> Int {
            (Int(bytes[i] - 97) * 26 + Int(bytes[j] - 97)) * 26 + Int(bytes[k] - 97)
        }
        var result = [key(0, 1, 2)]
        if bytes.count == 4 {
            for other in [key(0, 1, 3), key(0, 2, 3), key(1, 2, 3)] where !result.contains(other) {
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
        var offsets = Set<UInt16>()
        for key in Self.typoStartKeys(typed) {
            offsets.formUnion(postings(for: key))
        }
        var results = [(word: String, cost: Double)]()
        // Overlapping lists must be deduplicated and restored to frequency
        // order. Only full spelling matches consume the candidate budget.
        let candidates = offsets.map { completionEntries[Int($0)] }.sorted { $0.rank < $1.rank }
        for item in candidates {
            if item.rank >= 15_000 && predictor == nil { break }
            let rawWord = word(atOffset: item.wordOffset, length: item.wordLength)
            let lower = rawWord.lowercased()
            guard let value = cost(Self.withoutApostrophes(lower)) else { continue }
            let display = Self.canonicalCompletions[lower] ?? rawWord
            results.append((display, value))
            if results.count == limit { break }
        }
        return results
    }

    func completions(forPrefix prefix: String, limit: Int = 5) -> [(word: String, rank: Int)] {
        guard limit > 0, let firstByte = prefix.utf8.first, (97...122).contains(firstByte) else { return [] }
        let prefixBytes = Array(prefix.utf8)
        let prefixLen = prefixBytes.count
        let letterIdx = Int(firstByte - 97)
        let start = completionOffsets[letterIdx]
        let end = completionOffsets[letterIdx + 1]
        var result = [(word: String, rank: Int)]()
        result.reserveCapacity(limit)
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

    private let pitch: CGSize
    private let gapStart, gapEnd: Double
    private let topRowY, bottomRowY: Double
    private var centers = Array(repeating: [Point](), count: 26)

    init(keys: [(String, CGRect)]) {
        pitch = keys.first?.1.size ?? CGSize(width: 1, height: 1)
        // The two G centers delimit the thumb groups. Collapsing the empty split gap
        // keeps cross-gap swipes close to standard QWERTY proportions.
        let g = keys.filter { $0.0 == "g" }.map { $0.1.midX }
        gapStart = g.min() ?? 0
        gapEnd = g.max() ?? 0
        let ys = keys.map { Double($0.1.midY) }
        topRowY = ys.min() ?? 0
        bottomRowY = ys.max() ?? 0
        for (letter, frame) in keys {
            guard let byte = letter.utf8.first, (97...122).contains(byte) else { continue }
            let center = normalize(CGPoint(x: frame.midX, y: frame.midY))
            centers[Int(byte - 97)].append(center)
        }
    }

    private func normalize(_ p: CGPoint) -> Point {
        let span = gapEnd - gapStart
        // Keep a small offset between duplicated left/right G and V while collapsing
        // the wide split gap so cross-gap turns match standard QWERTY geometry.
        let compressed = max(0, span - 0.35 * pitch.width)
        let progress = min(1, max(0, (p.x - gapStart) / max(span, 1)))
        let rawY = Double(p.y)
        // Continuous vertical compression avoids abrupt discontinuities when a finger
        // crosses the top number-row band or mildly overshoots below the bottom row.
        let adjustedY: Double
        let topBand = 1.35 * pitch.height
        let bottomBand = 1.0 * pitch.height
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
        return Point(x: (p.x - compressed * progress) / pitch.width, y: adjustedY / pitch.height)
    }

    // The learned model uses ten columns and three rows. Map the two
    // copies of G and V to the same column. The template scorer still
    // considers each physical route and allows overshoots on both edges.
    private func modelPoint(_ p: CGPoint) -> CGPoint {
        let gap = min(max(0, p.x - gapStart), gapEnd - gapStart)
        let x = (p.x - gapStart - gap) / pitch.width + 5
        let y = (p.y - topRowY) / pitch.height + 0.5
        return CGPoint(x: min(10, max(0, x)), y: min(3, max(0, y)))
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

    private struct Candidate {
        let word: String
        var score: Double
        let geometry: Double
        let error: Double
    }

    func candidates(for input: [CGPoint], lexicon: SwipeLexicon = .shared,
                    extraBuckets: [Int: [SwipeLexicon.Entry]] = [:],
                    context: SurroundingContext? = nil,
                    contextModel: ContextLanguageModel = .shared) -> [String] {
        guard let first = input.first, let last = input.last else { return [] }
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
        // Reject same-key back-and-forth jitter regardless of cumulative length;
        // real start==end words (e.g. "pop", "dad", "did") travel away to a neighbor key.
        let sameKey = closestKey(origin) == closestKey(end)
        if sameKey && maxDisplacementSq < 0.52 { return [] }
        if !sameKey && maxDisplacementSq < 0.11 { return [] }

        let starts = nearby(origin)
        var ends = nearby(end)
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
        let gesture = lexicon.swipeModel?.predict(input.map(modelPoint), split: gapEnd > gapStart)
        // A longer lift-off flick can put the last key beyond both
        // endpoint searches. Admit at most one more bucket per start.
        if let likely = gesture?.likelyEnd, !ends.contains(likely) { ends.append(likely) }
        let poolLimit = (useContext || gesture != nil) ? 14 : 3
        // Shortlist by letter presence before doing the ordered alignment.
        // With no gesture model we can still use the old exact context bound.
        let margin: Double
        if gesture != nil {
            margin = 2
        } else if let context, useContext {
            let bounds = contextModel.swipeCostBounds(in: context)
            margin = bounds.maxBonus + bounds.maxPenalty + 0.01
        } else {
            margin = 0
        }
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

        func scoreCandidate(prior: Double, keyCount: Int, keyAt: (Int) -> UInt8, word: () -> String) {
            // Use unordered letter evidence only to find a shortlist. The
            // geometric acceptance threshold also applies with a model.
            let rough = 0.14 * (gesture?.roughCost(count: keyCount, keyAt: keyAt) ?? 0)
            var bestScore = 3.05
            if best.count == poolLimit { bestScore = min(bestScore, best[poolLimit - 1].score - rough) }
            if best.count >= 3 {
                bestScore = min(bestScore, best[2].score + margin - rough)
            }
            guard prior < bestScore else { return }
            // For repeated G and V, compare both routes. Bound the
            // search even for unusual words with many repetitions.
            var variants = 1
            var variant = 0
            var matches = false
            repeat {
                ideal.removeAll(keepingCapacity: true)
                var bit = 1
                var distance = 0.0, miss = 0.0
                for keyIdx in 0..<keyCount {
                    let code = keyAt(keyIdx)
                    let locations = centers[Int(code)]
                    guard !locations.isEmpty else { break }
                    let side = locations.count > 1 && variant & bit != 0 ? 1 : 0
                    let point = locations[side]
                    if !ideal.isEmpty && ideal.count < keyCount - 1 {
                        miss += misses[Int(code)][side]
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
                let missTerm = keyCount > 2 ? 1.10 * miss / Double(interiorCount) : 0.0

                let mismatch = abs(distance - length) / max(distance, length)
                // Corner-cutting shortens strokes; penalize traces noticeably longer than the template.
                let excessLength = max(0.0, length - distance - 0.6) / max(distance, length)
                let baseFull = prior + missTerm + 0.55 * (startError + endError)
                    + 0.65 * mismatch * mismatch + 1.15 * excessLength

                var baseHook = Double.infinity
                if let hook, let hookEnd = hook.trace.last {
                    let hookEndErr = Self.softSquared(hookEnd.squaredDistance(ideal[ideal.count - 1]), deadZone: 0.08, cap: 3.5)
                    if hookEndErr + 0.08 < endError {
                        let hookMismatch = abs(distance - hook.length) / max(distance, hook.length)
                        let hookExcess = max(0.0, hook.length - distance - 0.6) / max(distance, hook.length)
                        baseHook = prior + missTerm + 0.55 * (startError + hookEndErr)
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
                let candidateWord = word()
                let candidate = Candidate(word: candidateWord, score: bestScore + rough,
                                          geometry: bestScore, error: bestScore - prior)
                if let existing = best.firstIndex(where: { $0.word.lowercased() == candidateWord.lowercased() }) {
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

        for start in starts {
            for finish in ends {
                let bucketIndex = start * 26 + finish
                let baseStart = lexicon.bucketOffsets[bucketIndex]
                let baseEnd = lexicon.bucketOffsets[bucketIndex + 1]
                for idx in baseStart..<baseEnd {
                    let entry = lexiconEntries[idx]
                    let keyStart = Int(entry.keyOffset)
                    scoreCandidate(prior: Double(entry.prior), keyCount: Int(entry.keyCount), keyAt: { offset in
                        lexiconKeyBytes[keyStart + offset]
                    }, word: {
                        lexicon.word(atOffset: entry.wordOffset, length: entry.wordLength)
                    })
                }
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
        // Apply the same cutoff to early entries as to later ones.
        if gesture != nil, best.count > 3 {
            let cutoff = best[2].score + margin
            best.removeAll { $0.score > cutoff }
        }
        return rerank(best, gesture: gesture, lexicon: lexicon,
                      context: useContext ? context : nil, contextModel: contextModel)
    }

    private func rerank(_ pool: [Candidate], gesture: SwipeModel.Prediction?, lexicon: SwipeLexicon,
                        context: SurroundingContext?, contextModel: ContextLanguageModel) -> [String] {
        guard pool.count > 1 else { return pool.map(\.word) }
        // A deliberate stroke through the key centers is stronger evidence
        // than inferred turns. Fade in the learned scores as the best fit
        // gets worse. Exclude word frequency when measuring that fit.
        let close = 0.10
        let weight = gesture == nil ? 0 : min(1, pool.reduce(close) { min($0, $1.error) } / close)
        var ranked = pool
        for i in ranked.indices {
            let item = pool[i]
            let contextCost = context.map { contextModel.swipeCostAdjustment(for: item.word, in: $0) } ?? 0
            var score = item.geometry + (gesture == nil ? 1 : 1.5) * contextCost
            if let gesture {
                score -= 0.5 * max(0, 1 - item.error / close)
                score += 0.14 * weight * gesture.cost(for: item.word)
            }
            ranked[i].score = score
        }
        func order(_ lhs: Candidate, _ rhs: Candidate) -> Bool {
            if lhs.score != rhs.score { return lhs.score < rhs.score }
            return lhs.geometry < rhs.geometry
        }
        ranked.sort(by: order)

        // Only run the word predictor when it could change the winner.
        // Leave two-sided edits to the phrase model.
        let scale = 0.08 * weight
        if ranked[1].score - ranked[0].score < 9 * scale,
           let context, !context.afterClauseBreak, context.next1 == nil,
           context.previous1 != nil || context.atSentenceStart, let predictor = lexicon.predictor {
            let history = [context.previous2, context.previous1].compactMap { $0 }
            let prediction = predictor.predict(history: history)
            for i in ranked.indices {
                let word = ranked[i].word.lowercased()
                if let evidence = prediction.logProbabilities(for: word) {
                    ranked[i].score -= scale * min(9, max(0, 12 + evidence.context))
                }
            }
            ranked.sort(by: order)
        }
        return ranked.prefix(3).map(\.word)
    }
}
