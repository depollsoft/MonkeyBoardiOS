import UIKit

/// Multi-language autocorrection, diacritic/hamza restoration, German noun casing,
/// layout-aware tap-position decoding, next-word prediction, and prefix completion
/// for every installed non-English language pack.
extension Completions {
    struct MultilingualTuning: Sendable {
        /// Minimum score advantage for restoring an ambiguous diacritic/accent pair (e.g. esta -> está).
        var ambiguousDiacriticMargin: Double = 1.6
        /// The same for the pairs in `ambiguousDiacriticPairs`, when it differs.
        var accentPairMargin: Double?
        /// Maximum edit distance cost for single-edit automatic correction.
        var maxSingleEditCost: Double = 2.6
        /// Minimum language score advantage over literal/unknown threshold for tap-position decoding.
        var tapLeadMargin: Double = 1.4
        /// Maximum edit cost for two-slip automatic correction on words >= 5 letters.
        var maxTwoSlipCost: Double = 2.4
        /// Whether to automatically capitalize German nouns from the lexicon.
        var restoreLexiconCapitalization: Bool = false

        /// How much likelier a common word must be than a noun that only the system dictionary knows.
        var dictionaryNounMargin = 1.5

        /// Spellings that commonly take an accent at the start of a sentence, offered as strip
        /// alternatives when no following context disambiguates them.
        var openingAccents = [String: String]()

        // Costs of one slip. An edit's score is its language score minus `editWeight * cost`.
        var editWeight = 2.1
        var swapCost = 0.42
        var omissionCost = 1.00
        var repeatedKeyCost = 0.50
        var strayKeyCost = 0.85
        /// Leaving out an accent the typed letter doesn't have.
        var missingAccentCost = 0.12
        /// Replacing an accent the user typed, or adding a different one.
        var changedAccentCost = 0.90

        // How much likelier a neighbor must be before the taps override a valid word. Words outside
        // `commonWords` include misspellings, so they need less, and least if the dictionary rejects them.
        var commonTapMargin = 4.8
        var midRankTapMargin = 3.5
        var uncommonTapMargin = 3.5
        var rejectedTapMargin = 3.5
        var uncommonTapLimit = 4.2

        // The same for a swapped, missing or extra key, which taps can't show.
        var commonEditMargin = 6.0
        var commonEditLead = 2.5
        var commonEditRank = 1_500
        var uncommonEditMargin = 4.2
        var uncommonEditRank = 1_000
        var rejectedEditMargin = 4.2
        var rejectedEditRank = 1_000

        // Two slips in one word reach many spellings. Ask for a clear winner.
        var twoSlipWeight = 1.8
        var twoSlipLead = 2.0
        var twoSlipFloor = -12.5
        var twoSlipMaxCost = 1.45
        var twoSubstitutionLead = 1.2
        var twoSubstitutionFloor = -11.5
        /// Only look for two slips when the best single edit scores below this.
        var weakEditScore = -10.0
        var twoSlipOverEditMargin = 2.0

        /// How far a single edit must beat an accent restoration that yields an uncommon word.
        var editOverAccentMargin = 3.0
        var editOverAccentRank = 1_000

        static func forLanguage(_ language: KeyboardLanguage) -> MultilingualTuning {
            var t = MultilingualTuning()
            switch language {
            case .german:
                t.restoreLexiconCapitalization = true
                t.ambiguousDiacriticMargin = 1.65
            case .spanish:
                t.ambiguousDiacriticMargin = 1.35
                t.openingAccents = ["que": "qué", "como": "cómo", "donde": "dónde", "cual": "cuál", "cuales": "cuáles",
                                    "cuantos": "cuántos", "cuantas": "cuántas"]
            case .french:
                t.ambiguousDiacriticMargin = 1.35
                t.openingAccents = ["ou": "où"]
            case .portuguese:
                t.ambiguousDiacriticMargin = 1.35
            case .italian:
                t.ambiguousDiacriticMargin = 0.5
            case .polish:
                t.ambiguousDiacriticMargin = 1.20
                t.changedAccentCost = 1.25
            case .czech:
                t.ambiguousDiacriticMargin = 1.25
                t.changedAccentCost = 1.25
            case .greek:
                t.ambiguousDiacriticMargin = 1.20
            case .romanian:
                t.ambiguousDiacriticMargin = 1.48
                t.changedAccentCost = 1.25
            case .vietnamese:
                t.ambiguousDiacriticMargin = 1.95
                t.changedAccentCost = 1.25
            case .arabic:
                t.ambiguousDiacriticMargin = 1.15
            case .persian:
                t.ambiguousDiacriticMargin = 1.15
                t.editOverAccentMargin = 1.2
                t.editOverAccentRank = 1_500
            case .russian, .ukrainian:
                t.ambiguousDiacriticMargin = 1.55
            case .turkish:
                t.ambiguousDiacriticMargin = 1.35
                t.maxSingleEditCost = 1.35
                t.changedAccentCost = 1.25
            case .swedish:
                t.ambiguousDiacriticMargin = 1.35
                t.accentPairMargin = 0.5
            case .indonesian, .dutch, .hebrew, .english:
                break
            }
            return t
        }
    }

    private func activeModels(for language: KeyboardLanguage) -> (lexicon: SwipeLexicon, context: ContextLanguageModel) {
        let lexicon = SwipeLexicon.shared(for: language)
        let model = injectedContextModel ?? ContextLanguageModel.shared(for: language)
        return (lexicon, model)
    }

    nonisolated static func computeMultilingualPrediction(
        for context: WordContext, lexicon: SwipeLexicon, model: ContextLanguageModel
    ) -> EnglishPredictor.Prediction? {
        let surrounding = context.surrounding
        guard model.isLoaded, surrounding.next1 == nil, !surrounding.beforeClauseBreak,
              let predictor = lexicon.predictor else { return nil }
        if context.history.isEmpty && context.prefix.count >= 2 {
            return predictor.unconditioned
        }
        return predictor.predict(history: context.predictionHistory)
    }

    private static func multilingualTapCost(_ distanceSquared: Double) -> Double {
        -log(0.97 * exp(-distanceSquared / 0.17) + 0.03 * exp(-distanceSquared) + 1e-5)
    }

    /// Layout-aware Damerau-Levenshtein edit cost (returns nil if > 1 edit). Letters typed without
    /// their accents still match, so "pagian" is one swap away from "página".
    private static func singleEditCost(_ typed: String, _ candidate: String, alphabet: KeyboardAlphabet,
                                       tuning: MultilingualTuning) -> Double? {
        let a = Array(typed)
        let b = Array(candidate)
        let n = a.count, m = b.count
        guard abs(n - m) <= 1, n >= 2, m >= 2 else { return nil }

        var accents = 0.0
        func matches(_ i: Int, _ j: Int) -> Bool {
            if a[i] == b[j] { return true }
            guard let key = alphabet.keyIndex(for: a[i]), alphabet.keys[key] == a[i],
                  key == alphabet.keyIndex(for: b[j]) else { return false }
            accents += tuning.missingAccentCost
            return true
        }

        if n == m {
            var diffs = [Int]()
            for i in 0..<n where !matches(i, i) {
                diffs.append(i)
                if diffs.count > 2 { return nil }
            }
            if diffs.isEmpty { return accents }
            if diffs.count == 1 {
                let i = diffs[0]
                let typedKeyIdx = alphabet.keyIndex(for: a[i]) ?? -1
                let dist = alphabet.keyDistance(typedKeyIdx,
                                                alphabet.keyIndex(for: b[i]) ?? -1)
                if dist == 0 { return accents + tuning.changedAccentCost }
                let explicitPenalty = (typedKeyIdx >= 0 && a[i] != alphabet.keys[typedKeyIdx]) ? 0.25 : 0.0
                return accents + (dist <= 1.45 ? 0.55 + 0.35 * dist : 1.75 + min(1.5, 0.25 * dist)) + explicitPenalty
            }
            // Adjacent transposition (very high-confidence human typing slip)
            if diffs[1] == diffs[0] + 1, matches(diffs[0], diffs[1]), matches(diffs[1], diffs[0]) {
                return accents + tuning.swapCost
            }
            return nil
        }

        if n + 1 == m {
            // Omission (missing letter in typed)
            var i = 0, j = 0, skipped = -1
            while i < n && j < m {
                if matches(i, j) {
                    i += 1; j += 1
                } else if skipped == -1 {
                    skipped = j; j += 1
                } else {
                    return nil
                }
            }
            return accents + tuning.omissionCost
        }

        // Extra letter (doubled or stray neighbor)
        var i = 0, j = 0, extra = -1
        while i < n && j < m {
            if matches(i, j) {
                i += 1; j += 1
            } else if extra == -1 {
                extra = i; i += 1
            } else {
                return nil
            }
        }
        if extra == -1 { extra = n - 1 }
        if a[extra] == "'" && ((extra > 0 && a[extra - 1] == "'") || (extra + 1 < n && a[extra + 1] == "'")) {
            return accents + 0.30
        }
        let doubled = (extra > 0 && a[extra] == a[extra - 1]) || (extra + 1 < n && a[extra] == a[extra + 1])
        if doubled { return accents + tuning.repeatedKeyCost }
        let nearLeft = extra > 0 && alphabet.keyDistanceSquared(a[extra], a[extra - 1]) <= 2.15
        let nearRight = extra + 1 < n && alphabet.keyDistanceSquared(a[extra], a[extra + 1]) <= 2.15
        let initialPenalty = extra == 0 ? 0.35 : 0.0
        let extraKeyIdx = alphabet.keyIndex(for: a[extra]) ?? -1
        let explicitPenalty = (extraKeyIdx >= 0 && a[extra] != alphabet.keys[extraKeyIdx]) ? 0.35 : 0.0
        return accents + ((nearLeft || nearRight) ? tuning.strayKeyCost : 1.65) + initialPenalty + explicitPenalty
    }

    /// Bounded two-slip edit cost for words >= 5 characters (substitutions / transpositions / omissions).
    private static func twoEditCost(_ typed: String, _ candidate: String, alphabet: KeyboardAlphabet) -> Double? {
        let a = Array(typed)
        let b = Array(candidate)
        let n = a.count, m = b.count
        guard n >= 5, m >= 5, abs(n - m) <= 1 else { return nil }
        if n == m {
            var diffs = [Int]()
            for i in 0..<n where a[i] != b[i] {
                diffs.append(i)
                if diffs.count > 2 { return nil }
            }
            guard diffs.count == 2 else { return nil }
            let d0 = alphabet.keyDistance(alphabet.keyIndex(for: a[diffs[0]]) ?? -1,
                                          alphabet.keyIndex(for: b[diffs[0]]) ?? -1)
            let d1 = alphabet.keyDistance(alphabet.keyIndex(for: a[diffs[1]]) ?? -1,
                                          alphabet.keyIndex(for: b[diffs[1]]) ?? -1)
            guard d0 <= 1.55 && d1 <= 1.55 else { return nil }
            return 0.9 + 0.45 * (d0 + d1)
        }
        return nil
    }

    /// Evaluates language score combining neural WordPredictor, ContextLanguageModel, and vocabulary rank.
    private static func wordLanguageScore(
        _ lower: String,
        lexicon: SwipeLexicon,
        model: ContextLanguageModel,
        surrounding: SurroundingContext,
        prediction: EnglishPredictor.Prediction?
    ) -> Double {
        let rank = lexicon.commonWords[lower]
        let fit = model.isLoaded ? model.contextualFit(for: lower, in: surrounding) : 0
        if let prediction {
            return prediction.languageScore(lower, rank: rank, fit: fit)
        }
        let freq = -log(Double((rank ?? 35_000) + 6) * 10.0)
        return freq + 0.55 * fit
    }

    /// Tap-position decoding across the language's entire vocabulary using the active key layout.
    private func multilingualTapMatches(
        for lower: String,
        context: WordContext,
        lexicon: SwipeLexicon,
        model: ContextLanguageModel,
        prediction: EnglishPredictor.Prediction?,
        tapPoints: [CGPoint]?,
        keyMap: KeyboardKeyMap?,
        adjusted: Bool = false,
        validLimit: Double = 3.2
    ) -> [(word: String, score: Double, cost: Double)] {
        let alphabet = lexicon.alphabet
        let alphaCount = alphabet.count
        let keys = alphabet.keyIndices(for: lower)
        guard let tapPoints, let keyMap, context.atEnd, (2...20).contains(keys.count),
              tapPoints.count == keys.count else { return [] }

        var costs = [Float](repeating: 0, count: keys.count * alphaCount)
        var literal = 0.0
        let paces = context.tapPaces.flatMap { adjusted && $0.count == keys.count ? $0 : nil }
        for (i, point) in tapPoints.enumerated() {
            let bias = adjusted ? calibration.offset(at: point, in: keyMap) : .zero
            let aim = CGPoint(x: point.x - bias.x * keyMap.pitch, y: point.y - bias.y * keyMap.rowHeight)
            let scale = adjusted ? 1.2 * (paces?[i].distanceScale ?? 1) : 1
            let original = alphabet.keys[Int(keys[i])]
            guard let raw = keyMap.normalizedDistanceSquared(from: point, to: original), raw <= 0.85 else { return [] }
            for letter in 0..<alphaCount {
                let ch = alphabet.keys[letter]
                guard let distance = keyMap.normalizedDistanceSquared(from: aim, to: ch,
                                                                     verticalWeight: adjusted ? 1.6 : 1) else { return [] }
                costs[i * alphaCount + letter] = Float(Self.multilingualTapCost(distance * scale))
            }
            literal += Double(costs[i * alphaCount + Int(keys[i])])
        }

        let isValid = lexicon.commonWords[lower] != nil || lexicon.containsSpelling(lower)
        let limit = adjusted ? 9.0 : (keys.count == 2 ? 3.2 : isValid ? validLimit : 6.8)
        var spellings = [(word: String, rank: Int, cost: Double)]()
        lexicon.forEachSpelling(nearTaps: costs, limit: Float(literal + limit)) { word, rank, cost in
            guard word != lower else { return }
            spellings.append((word, rank, cost - literal))
        }
        guard !spellings.isEmpty else { return [] }

        let nearby = spellings.map { item in
            let priorHint = prediction?.logProbabilities(for: item.word)?.context ?? -log(Double(item.rank + 20) * 30.0)
            return (word: item.word, rank: item.rank, cost: item.cost, order: item.cost - 0.55 * priorHint)
        }.sorted { ($0.order, $0.word) < ($1.order, $1.word) }

        var scored = nearby.prefix(12).map { item -> (word: String, score: Double, cost: Double) in
            let langScore = Self.wordLanguageScore(
                item.word, lexicon: lexicon, model: model,
                surrounding: context.surrounding, prediction: prediction
            )
            return (item.word, langScore - item.cost, item.cost)
        }
        scored.sort { ($1.score, $0.word) < ($0.score, $1.word) }
        return scored
    }

    // Give the adjusted trace a vote only after the ordinary decoder abstains.
    // Require an actual change of key. Accent and case variants are decided
    // independently by the language's restoration rules.
    private func calibratedMultilingualMatch(
        _ lower: String, context: WordContext, lexicon: SwipeLexicon, model: ContextLanguageModel,
        prediction: EnglishPredictor.Prediction?, taps: [CGPoint]?, map: KeyboardKeyMap?, valid: Bool
    ) -> String? {
        let language = context.language
        let alphabet = lexicon.alphabet
        guard let taps, let map, context.atEnd, calibration.isReady(for: language, map: map),
              (2...20).contains(taps.count), let keys = TapCalibration.keys(for: lower, language: language),
              keys.count == taps.count, zip(keys, taps).contains(where: { code, point in
                  (map.normalizedDistanceSquared(from: point, to: alphabet.keys[Int(code)]) ?? 0) > 0.1
              }) else { return nil }
        let ranked = multilingualTapMatches(for: lower, context: context, lexicon: lexicon, model: model,
                                            prediction: prediction, tapPoints: taps, keyMap: map, adjusted: true)
        guard let best = ranked.first, best.cost < 1.5, lexicon.commonWords[best.word] != nil,
              best.score - (ranked.dropFirst().first?.score ?? -.infinity) > (best.cost < 0 ? 1 : 2),
              let target = TapCalibration.keys(for: best.word, language: language),
              target.count == keys.count, keys != target else { return nil }
        let typed = Array(lower)
        let candidate = Array(best.word)
        var previousChange: Int?
        for i in keys.indices {
            let key = alphabet.keys[Int(keys[i])]
            // Keep explicit accents or hamzas, including on unchanged keys.
            guard typed[i] == key || typed[i] == candidate[i] else { return nil }
            if keys[i] == target[i] { continue }
            if previousChange == i - 1 { return nil }
            previousChange = i
            guard let from = map.normalizedDistanceSquared(from: taps[i], to: key),
                  let to = map.normalizedDistanceSquared(from: taps[i], to: alphabet.keys[Int(target[i])]),
                  to - from < (valid ? 0.32 : 0.55) else { return nil }
        }
        // A landing cannot distinguish tones on the same key (cho vs
        // chó). Leave those choices to the strip and restoration rules.
        let folded = alphabet.fold(best.word)
        let alternatives = (lexicon.foldedSpellings[folded] ?? []) + [folded]
        for spelling in alternatives {
            let other = language.lowercased(spelling)
            guard other != best.word, lexicon.commonWords[other] != nil,
                  alphabet.keyIndices(for: other) == target else { continue }
            return nil
        }
        if valid {
            // Frequency alone should not turn a correctly typed word into
            // a common neighbor when the phrase model has no evidence.
            guard model.contextualFit(for: best.word, in: context.surrounding) > 0 else { return nil }
            let literal = Self.wordLanguageScore(lower, lexicon: lexicon, model: model,
                                                 surrounding: context.surrounding, prediction: prediction)
            guard best.score > literal + 3.5, best.cost < 0 else { return nil }
        } else if best.score < (keys.count == 2 ? -8.0 : -9.5 - Double(keys.count)) {
            return nil
        }
        return context.styled(lexicon.displayWord(for: best.word))
    }

    // Compare structural repairs on physical keys, independent of UTF-8 width.
    // Require a complete trace, no unfinished prefix and no single-edit rival.
    private func structuralRepair(
        _ lower: String, candidates: [String], context: WordContext, lexicon: SwipeLexicon, model: ContextLanguageModel,
        prediction: EnglishPredictor.Prediction?, tuning: MultilingualTuning, taps: [CGPoint]?, map: KeyboardKeyMap?
    ) -> (word: String, score: Double)? {
        let alphabet = lexicon.alphabet
        guard let taps, let map, context.atEnd, (5...18).contains(taps.count),
              let keys = TapCalibration.keys(for: lower, language: context.language),
              keys.count == taps.count, zip(keys, taps).allSatisfy({ code, point in
                  (map.normalizedDistanceSquared(from: point, to: alphabet.keys[Int(code)]) ?? .infinity) <= 0.85
              }),
              lexicon.completions(forPrefix: lower, limit: 1).isEmpty else { return nil }
        var matches = [(word: String, score: Double, cost: Double)]()
        for word in candidates {
            guard let target = TapCalibration.keys(for: word, language: context.language),
                  let cost = Self.twoSlipCost(keys, target: target, distance: {
                      alphabet.keyDistance(Int($0), Int($1))
                  }) else { continue }
            let score = Self.wordLanguageScore(word, lexicon: lexicon, model: model,
                                                surrounding: context.surrounding, prediction: prediction)
            matches.append((word, score - tuning.twoSlipWeight * cost, cost))
        }
        matches.sort { $0.score > $1.score }
        guard let best = matches.first, best.cost <= tuning.twoSlipMaxCost, best.score >= tuning.twoSlipFloor,
              best.score - (matches.dropFirst().first?.score ?? -.infinity) > tuning.twoSlipLead else { return nil }
        // Preserve explicitly typed variants, including Vietnamese tones.
        let variants = lower.filter { !alphabet.keys.contains($0) }
        guard variants.isEmpty || variants == best.word.filter({ !alphabet.keys.contains($0) }) else { return nil }
        let target = alphabet.keyIndices(for: best.word)
        // Don't invent an accented ending with no corresponding tap.
        if target.count > keys.count, let last = best.word.last, last != lower.last,
           !alphabet.keys.contains(last) { return nil }
        // Prefixes and endings often carry meaning. Without sentence
        // context, don't discard them to make a rare word fit.
        if best.cost > 1.05, !context.surrounding.hasNeighborWords,
           keys.first != target.first || keys.last != target.last,
           (lexicon.commonWords[best.word] ?? .max) >= 2_500 { return nil }
        // If we remove a stray key, don't also guess a different ending.
        // Dropping the last tap itself leaves the previous key intact.
        if best.cost > 1.05, keys.count == target.count + 1,
           keys.last != target.last, keys[keys.count - 2] != target.last { return nil }
        // Two edits clustered in one ending can be a legitimate inflection.
        // Recheck only the winner, keeping close rivals in the margin above.
        guard let separated = Self.twoSlipCost(keys, target: target, minimumGap: best.cost > 1.05 ? 2 : 1,
                                               distance: { alphabet.keyDistance(Int($0), Int($1)) }),
              separated <= best.cost else { return nil }
        // Two substitutions already had a chance in the existing decoder.
        guard keys.count != target.count || zip(keys, target).count(where: { $0 != $1 }) != 2 else { return nil }
        if min(keys.count, target.count) < 6 && (best.cost > 1.05 || best.score < -10) { return nil }
        return (best.word, best.score)
    }

    /// Restores missing diacritics, Arabic hamzas, or German noun capitalization.
    private func diacriticOrCaseRestoration(
        raw: String,
        lower: String,
        context: WordContext,
        lexicon: SwipeLexicon,
        model: ContextLanguageModel,
        prediction: EnglishPredictor.Prediction?,
        tuning: MultilingualTuning
    ) -> (auto: String?, alternatives: [String]) {
        let language = context.language
        let folded = lexicon.alphabet.fold(lower)

        if Self.isNonLatinLanguage(language),
           let handled = nonLatinDiacriticRestoration(
               raw: raw, lower: lower, folded: folded, context: context,
               lexicon: lexicon, model: model, prediction: prediction, tuning: tuning
           ) {
            return handled
        }

        // 1. German capitalization: nouns from the vocabulary (e.g. "haus" -> "Haus") and
        // unambiguous nominalized verbs after "beim"/"zum"/"vom"/"ums" (e.g. "beim Schwimmen").
        if tuning.restoreLexiconCapitalization, raw == lower {
            if let canonical = lexicon.canonicalForms[lower], canonical != lower {
                // "Spass" and "Zuge" are in the vocabulary too, but "Spaß" and "Züge" are likelier.
                func score(_ word: String) -> Double {
                    Self.wordLanguageScore(language.lowercased(word), lexicon: lexicon, model: model,
                                           surrounding: context.surrounding, prediction: prediction)
                }
                let accented = ((lexicon.foldedSpellings[lower] ?? []) + [language.ambiguousDiacriticPairs[lower]].compactMap { $0 })
                    .max { score($0) < score($1) }
                if let accented, score(accented) > score(lower) + 1 { return (accented, [accented, canonical]) }
                return (canonical, [canonical])
            }
            if Self.isGermanNominalizedVerb(lower, context: context, lexicon: lexicon) {
                let capitalized = language.capitalizedFirst(lower)
                return (capitalized, [capitalized])
            }
            if Self.mayBeFormalGermanSie(lower, context: context) {
                return (nil, ["Sie"])
            }
        }

        // 2. Ambiguous diacritic pairs (e.g. esta/está, si/sí, a/à, ou/où, e/è, schon/schön).
        if let accented = language.ambiguousDiacriticPairs[lower] {
            let accentedLower = language.lowercased(accented)
            let bareScore = Self.wordLanguageScore(
                lower, lexicon: lexicon, model: model,
                surrounding: context.surrounding, prediction: prediction
            )
            let accentedScore = Self.wordLanguageScore(
                accentedLower, lexicon: lexicon, model: model,
                surrounding: context.surrounding, prediction: prediction
            )
            if accentedScore >= bareScore + (tuning.accentPairMargin ?? tuning.ambiguousDiacriticMargin) {
                return (accented, [accented])
            }
            return (nil, [accented])
        }

        // 3. Explicit high-confidence substitutions (contractions, elisions, common unaccented forms).
        if let sub = language.substitutions[lower], language.lowercased(sub) != lower || sub != raw {
            let subLower = language.lowercased(sub)
            let bareRank = lexicon.commonWords[lower]
            let subRank = lexicon.commonWords[subLower]
            if bareRank == nil || lower == subLower || (subRank != nil && subRank! * 4 < bareRank!) {
                return (sub, [sub])
            }
        }

        // 3b. Turkish 4-way vowel harmony on bare interrogative clitics (mi/mı, mu/mü, misiniz/mısınız, etc.).
        if language == .turkish, lower == folded,
           let harmonized = Self.turkishInterrogativeHarmony(lower: lower, previous: context.surrounding.previous1, lexicon: lexicon) {
            return (harmonized, [harmonized])
        }

        // 4. General folded-form restoration from the lexicon (e.g. "telefono" -> "teléfono", "انا" -> "أنا").
        // Only run when the user typed the bare/unaccented form (lower == folded) so we NEVER
        // overwrite an explicitly typed accent or Arabic hamza (e.g. "إن" must never become "أن").
        if lower == folded,
           let candidates = Self.foldedRestorationCandidates(for: folded, language: language, lexicon: lexicon),
           !candidates.isEmpty {
            let bareRank = lexicon.commonWords[lower]
            // Score all canonical accented candidates in context.
            let ranked = candidates.map { display -> (display: String, lower: String, score: Double) in
                let candLower = language.lowercased(display)
                let score = Self.wordLanguageScore(
                    candLower, lexicon: lexicon, model: model,
                    surrounding: context.surrounding, prediction: prediction
                )
                return (display, candLower, score)
            }.sorted { $0.score > $1.score }

            if let best = ranked.first {
                let bestRank = lexicon.commonWords[best.lower] ?? 20_000
                // If bare spelling isn't a top-12k common word, restore an accented common word even if
                // an unaccented subtitle variant exists in the rare tail (e.g. lagrimas -> lágrimas).
                if bareRank == nil && bestRank < 12_000 {
                    if Self.isDiacriticLatin(language) {
                        if lower.count == 3 && bestRank >= 3_500 {
                            return (nil, ranked.map(\.display))
                        }
                        return (best.display, ranked.map(\.display))
                    }
                    if ranked.count == 1 || best.score >= ranked[1].score + 0.5 {
                        return (best.display, ranked.map(\.display))
                    }
                    return (nil, ranked.map(\.display))
                }
                if bareRank == nil && !lexicon.containsSpelling(lower) {
                    if Self.isDiacriticLatin(language) {
                        if lower.count == 3 {
                            return (nil, ranked.map(\.display))
                        }
                        return (best.display, ranked.map(\.display))
                    }
                    if ranked.count == 1 || best.score >= ranked[1].score + 0.6 {
                        return (best.display, ranked.map(\.display))
                    }
                    return (nil, ranked.map(\.display))
                }
                // Both bare and accented spellings exist in commonWords (e.g. pasara/pasará, change/changé):
                // let context + neural predictor disambiguate when evidence is decisive.
                let bareScore = Self.wordLanguageScore(
                    lower, lexicon: lexicon, model: model,
                    surrounding: context.surrounding, prediction: prediction
                )
                let margin: Double
                if Self.isDiacriticLatin(language) {
                    margin = Self.diacriticLatinMargin(
                        language: language, lower: lower, bareRank: bareRank,
                        bestLower: best.lower, bestRank: bestRank,
                        model: model, surrounding: context.surrounding, tuning: tuning
                    )
                } else {
                    margin = (bareRank != nil && bareRank! >= 1_500 && bestRank * 4 < bareRank!)
                        ? max(0.85, tuning.ambiguousDiacriticMargin - 0.45)
                        : tuning.ambiguousDiacriticMargin
                }
                if best.score >= bareScore + margin {
                    return (best.display, ranked.map(\.display))
                }
                return (nil, ranked.map(\.display))
            }
        }
        if context.surrounding.atSentenceStart, context.surrounding.next1 == nil,
           let accented = tuning.openingAccents[lower] {
            return (nil, [accented])
        }
        return (nil, [])
    }

    /// A verb after "beim", "zum", "vom", or "ums" is a noun ("beim Schwimmen").
    private static func isGermanNominalizedVerb(_ lower: String, context: WordContext, lexicon: SwipeLexicon) -> Bool {
        guard let previous = context.surrounding.previous1, !context.surrounding.afterClauseBreak else { return false }
        guard ["beim", "zum", "vom", "ums"].contains(previous), lower.count >= 5, lower.hasSuffix("en") else { return false }
        // Adjectives end the same way ("zum ersten Mal"), but verbs have no "-es" and do have a "-t".
        let stem = lower.dropLast(2)
        return !lexicon.containsSpelling(stem + "es") && !lexicon.containsSpelling(stem + "em")
            && lexicon.containsSpelling(stem + "t")
    }

    /// "Sind sie" or "Haben sie" may address formal "Sie" or plural "sie" ("they"). Offer "Sie"
    /// as a suggestion without overwriting the lowercase pronoun automatically.
    private static func mayBeFormalGermanSie(_ lower: String, context: WordContext) -> Bool {
        guard lower == "sie",
              let previous = context.surrounding.previous1, !context.surrounding.afterClauseBreak,
              context.history.count == 1, context.surrounding.previous2 == nil,
              !context.history.contains("<comma>") else { return false }
        return !["wen", "den"].contains(previous)
            && (previous == "sind" || ["en", "ern", "eln"].contains(where: previous.hasSuffix))
    }

    private static let checkerProbes: [KeyboardLanguage: String] = [
        .spanish: "xzqwkjv", .french: "xzqwkjv", .german: "xzqwkjv",
        .portuguese: "xzqwkjv", .italian: "xzqwkjv", .turkish: "xzqwkjv", .indonesian: "xzqwkjv",
        .vietnamese: "xzqwkjv", .dutch: "xzqwkjv", .polish: "xzqwkjv",
        .swedish: "xzqwkjv", .czech: "xzqwkjv", .romanian: "xzqwkjv",
        .russian: "йцкнгшщзх", .ukrainian: "йцкнгшщзх",
        .arabic: "ضصثقفغعهخ", .persian: "ضصثقفغعهخ",
        .hebrew: "קראטוןםפץ", .greek: "ςρτθπλξχψ"
    ]

    /// Cache whether UITextChecker actually rejects nonsense for each language on this OS.
    /// If the OS lacks a dictionary for a language (e.g. Arabic on some builds), UITextChecker
    /// returns NSNotFound for every string; we must not mistake that for a valid word.
    @MainActor
    private static var workingCheckerCache = [KeyboardLanguage: Bool]()

    private func hasWorkingSpellChecker(for language: KeyboardLanguage) -> Bool {
        if let cached = Self.workingCheckerCache[language] { return cached }
        guard let probe = Self.checkerProbes[language] else { return false }
        let range = NSRange(probe.startIndex..., in: probe)
        let works = checker.rangeOfMisspelledWord(in: probe, range: range, startingAt: 0, wrap: false,
                                                  language: language.textCheckerLanguage).location != NSNotFound
        Self.workingCheckerCache[language] = works
        return works
    }

    /// Checks whether a word is considered valid in the language's vocabulary or system spell checker.
    private func isValidMultilingualWord(_ lower: String, language: KeyboardLanguage, lexicon: SwipeLexicon) -> Bool {
        if lexicon.commonWords[lower] != nil { return true }
        if lower.count > 3 && lexicon.containsSpelling(lower) { return true }
        // Apple's Turkish and Vietnamese UITextChecker accept phonotactic non-words and single-slip typos
        // (e.g. tr "unttum", "psta", "bbaan"; vi "gày", "vùn", "bạnh"), blocking typo recovery.
        if language == .turkish || language == .vietnamese { return false }
        guard hasWorkingSpellChecker(for: language) else { return false }
        let range = NSRange(lower.startIndex..., in: lower)
        return checker.rangeOfMisspelledWord(in: lower, range: range, startingAt: 0, wrap: false,
                                             language: language.textCheckerLanguage).location == NSNotFound
    }

    private func multilingualCheckerGuesses(for lower: String, language: KeyboardLanguage) -> [String]? {
        guard hasWorkingSpellChecker(for: language) else { return [] }
        let range = NSRange(lower.startIndex..., in: lower)
        let misspelled = checker.rangeOfMisspelledWord(in: lower, range: range, startingAt: 0, wrap: false,
                                                       language: language.textCheckerLanguage)
        guard misspelled.location != NSNotFound else { return nil }
        return checker.guesses(forWordRange: range, in: lower, language: language.textCheckerLanguage) ?? []
    }

    /// Finds single-edit and transposition candidates using the language's layout geometry and spell checker.
    private func multilingualEditCandidates(
        for lower: String,
        context: WordContext,
        lexicon: SwipeLexicon,
        model: ContextLanguageModel,
        prediction: EnglishPredictor.Prediction?,
        tuning: MultilingualTuning,
        checkerGuesses: [String]
    ) -> [(word: String, display: String, score: Double, cost: Double)] {
        let language = context.language
        let alphabet = lexicon.alphabet
        let isNonLatin = Self.isNonLatinLanguage(language)
        let diacriticLatin = Self.isDiacriticLatin(language)
        let ranks = lexicon.commonWords
        var bestIndexByWord = [String: Int]()
        var rawCandidates = [(lower: String, display: String, cost: Double)]()

        func consider(_ candidateDisplay: String, overrideCost: Double? = nil) {
            let candLower = language.lowercased(candidateDisplay)
            guard candLower != lower else { return }
            guard let cost = overrideCost ?? Self.singleEditCost(lower, candLower, alphabet: alphabet, tuning: tuning) else { return }
            if language == .turkish && cost > tuning.maxSingleEditCost { return }
            if let existingIdx = bestIndexByWord[candLower] {
                if cost < rawCandidates[existingIdx].cost {
                    rawCandidates[existingIdx].cost = cost
                }
            } else {
                bestIndexByWord[candLower] = rawCandidates.count
                rawCandidates.append((candLower, lexicon.displayWord(for: candLower), cost))
            }
        }

        func considerWithFolded(_ cand: String) {
            if ranks[cand] != nil || (cand.count >= 4 && lexicon.containsSpelling(cand)) {
                consider(cand)
            }
            if language != .hebrew,
               let folded = Self.foldedRestorationCandidates(for: alphabet.fold(cand), language: language, lexicon: lexicon) {
                for f in folded { consider(f) }
            }
        }

        // 0. For diacritic-heavy Latin languages, include same-key folded candidates so deferred
        // rare diacritic restorations still compete at diacritic cost against typos.
        if diacriticLatin && lower == alphabet.fold(lower),
           let folded = Self.foldedRestorationCandidates(for: lower, language: language, lexicon: lexicon) {
            for f in folded { consider(f) }
        }

        // 1. System spell-checker guesses for this language.
        for guess in checkerGuesses.prefix(12) {
            consider(guess)
        }

        // 2. Local lexicon single-edit neighbors (transpositions, adjacent substitutions, omissions, extras).
        let chars = Array(lower)
        let n = chars.count

        // Adjacent transpositions (full 36k lexicon for agglutinative/inflected languages)
        if n >= 2 {
            for i in 0..<(n - 1) where chars[i] != chars[i + 1] {
                var copy = chars
                copy.swapAt(i, i + 1)
                considerWithFolded(String(copy))
            }
        }

        // Adjacent key substitutions on THIS language's layout (AZERTY, QWERTZ, Cyrillic, Arabic, etc.)
        if n >= 3 {
            for i in 0..<n {
                guard let keyIdx = alphabet.keyIndex(for: chars[i]) else { continue }
                for neighbor in alphabet.adjacentKeys[keyIdx] {
                    var copy = chars
                    copy[i] = alphabet.keys[neighbor]
                    considerWithFolded(String(copy))
                }
            }
        }

        // Deletion (extra character in typed)
        if n >= 4 {
            for i in 0..<n {
                var copy = chars
                copy.remove(at: i)
                considerWithFolded(String(copy))
            }
        }

        // Hebrew sofit (final-form) letter swaps (e.g. שלומ -> שלום, צריכ -> צריך).
        if language == .hebrew && n >= 2 {
            for i in 0..<n {
                guard let swapped = Self.hebrewSofitSwap[chars[i]] else { continue }
                var copy = chars
                copy[i] = swapped
                let cand = String(copy)
                if ranks[cand] != nil || (cand.count >= 4 && lexicon.containsSpelling(cand)) {
                    consider(cand, overrideCost: 0.20)
                }
            }
        }

        // Apostrophe / elision repairs (e.g. French "n''est" -> "n'est", "c'es" -> "c'est", "k'est" -> "n'est")
        if lower.contains("'") {
            let collapsed = lower.replacingOccurrences(of: "''", with: "'")
            if collapsed != lower && ranks[collapsed] != nil {
                consider(collapsed)
            }
            for comp in lexicon.completions(forPrefix: lower, limit: 4) where comp.word.count == lower.count + 1 {
                consider(comp.word)
            }
        }

        // Omission (missing character) via typoCompletions for words >= 3 chars
        if n >= 3 {
            let foldedLower = alphabet.fold(lower)
            let typoMatches = lexicon.typoCompletions(for: lower, limit: 24) { probe in
                guard abs(probe.count - foldedLower.count) <= 1 else { return nil }
                return Self.singleEditCost(foldedLower, probe, alphabet: alphabet, tuning: tuning)
            }
            for match in typoMatches {
                consider(match.word)
            }
        }

        // The typo index only covers longer words, so try every missing letter of a four-letter one.
        if n == 3 {
            for word in lexicon.commonSpellings(missingLetterFrom: lower) { consider(word) }
            if language == .vietnamese {
                let foldedChars = Array(alphabet.fold(lower))
                if foldedChars.count == 3 {
                    for pos in 0...3 {
                        var copy = foldedChars
                        copy.insert("a", at: pos)
                        for key in alphabet.keys {
                            copy[pos] = key
                            if let folded = Self.foldedRestorationCandidates(for: String(copy), language: language, lexicon: lexicon) {
                                for f in folded { consider(f) }
                            }
                        }
                    }
                }
            }
        }

        var scored = rawCandidates.map { item -> (word: String, display: String, score: Double, cost: Double) in
            let langScore = Self.wordLanguageScore(
                item.lower, lexicon: lexicon, model: model,
                surrounding: context.surrounding, prediction: prediction
            )
            let penalty = isNonLatin
                ? Self.nonLatinEditPenalty(
                    typed: lower, candidate: item.lower, baseCost: item.cost,
                    isCommon: ranks[item.lower] != nil, alphabet: alphabet
                )
                : tuning.editWeight * item.cost
            return (item.lower, item.display, langScore - penalty, item.cost)
        }
        scored.sort { ($1.score, $0.word) < ($0.score, $1.word) }
        return scored
    }

    /// Finds missing-space or accidental-bottom-row-key bigram splits for a language.
    private func multilingualBigramSplit(
        for lower: String,
        lexicon: SwipeLexicon,
        model: ContextLanguageModel,
        surrounding: SurroundingContext
    ) -> String? {
        let chars = Array(lower)
        let n = chars.count
        guard (4...24).contains(n) else { return nil }
        let ranks = lexicon.commonWords
        let bottom = lexicon.alphabet.bottomRowIndices
        var best: (phrase: String, score: Double)?

        func evalPair(_ left: String, _ right: String, penalty: Double) {
            guard left.count >= 1, right.count >= 2,
                  let r1 = ranks[left], let r2 = ranks[right],
                  r1 < 2_500, r2 < 4_000 else { return }
            let pairGain = model.isLoaded ? model.bigramGain(left, right) : 0
            guard pairGain > 1.2 || (r1 < 200 && r2 < 400) else { return }
            let score = pairGain - 0.18 * log(Double(r1 + 5)) - 0.18 * log(Double(r2 + 5)) - penalty
            if best == nil || score > best!.score {
                let d1 = lexicon.displayWord(for: left)
                let d2 = lexicon.displayWord(for: right)
                best = ("\(d1) \(d2)", score)
            }
        }

        // Omitted space
        for i in 1..<n {
            evalPair(String(chars[..<i]), String(chars[i...]), penalty: 0.4)
        }
        // Bottom-row key accidentally hit instead of Space
        if n >= 5 {
            for i in 1..<(n - 1) {
                if let keyIdx = lexicon.alphabet.keyIndex(for: chars[i]), bottom.contains(keyIdx) {
                    evalPair(String(chars[..<i]), String(chars[(i + 1)...]), penalty: 0.7)
                }
            }
        }
        return best?.phrase
    }

    /// A near miss or a swapped, missing or extra key can spell another word. The rarer that word is,
    /// the less evidence it takes to replace it.
    private func validWordRepair(
        _ lower: String, context: WordContext, lexicon: SwipeLexicon, model: ContextLanguageModel,
        prediction: EnglishPredictor.Prediction?, tuning: MultilingualTuning, taps: [CGPoint]?, map: KeyboardKeyMap?,
        isRejected: Bool
    ) -> String? {
        let rank = lexicon.commonWords[lower]
        let literal = Self.wordLanguageScore(lower, lexicon: lexicon, model: model,
                                             surrounding: context.surrounding, prediction: prediction)
        let tapCandidates = multilingualTapMatches(
            for: lower, context: context, lexicon: lexicon, model: model, prediction: prediction,
            tapPoints: taps, keyMap: map, validLimit: rank == nil ? tuning.uncommonTapLimit : 3.2
        )
        let tapMargin = lower.count == 2 ? tuning.commonTapMargin : (
            rank.map { $0 < 4_000 ? tuning.commonTapMargin : tuning.midRankTapMargin }
                ?? (isRejected ? tuning.rejectedTapMargin : tuning.uncommonTapMargin)
        )
        if let best = tapCandidates.first, best.score > literal + tapMargin,
           tapCandidates.count == 1 || best.score > tapCandidates[1].score + tuning.tapLeadMargin {
            let foldedLower = lexicon.alphabet.fold(lower)
            let sameFolded = lexicon.alphabet.fold(best.word) == foldedLower
            // Never let same-key tap decoding strip or swap an explicitly typed diacritic/tone/tonos.
            if !(sameFolded && (lower != foldedLower || Self.isDiacriticLatin(context.language))) {
                return best.word
            }
        }
        guard lower.count >= 3 else { return nil }
        if let rank {
            guard rank >= tuning.commonEditRank, context.atEnd, taps != nil,
                  context.surrounding.previous1 != nil, !context.surrounding.afterClauseBreak,
                  !context.surrounding.recentWords.contains(lower) else { return nil }
        }
        let edits = multilingualEditCandidates(
            for: lower, context: context, lexicon: lexicon, model: model,
            prediction: prediction, tuning: tuning, checkerGuesses: []
        )
        guard let best = edits.first, let bestRank = lexicon.commonWords[best.word] else { return nil }
        if rank == nil {
            let isSwap = best.cost <= 0.50
            let maximumRank = (isRejected ? tuning.rejectedEditRank : tuning.uncommonEditRank) * (isSwap ? 5 : 2) / 2
            let margin = (isRejected ? tuning.rejectedEditMargin : tuning.uncommonEditMargin) - (isSwap ? 0.4 : 0)
            return best.cost <= 1.20 && bestRank < maximumRank && best.score > literal + margin ? best.word : nil
        }
        // A substitution has a tap to judge by, and accents have their own rules.
        let isSwap = best.word.count == lower.count && best.cost < 0.6
        guard best.word.count != lower.count || isSwap,
              lexicon.alphabet.fold(best.word) != lexicon.alphabet.fold(lower),
              best.score > literal + tuning.commonEditMargin,
              edits.count == 1 || best.score > edits[1].score + tuning.commonEditLead,
              (tapCandidates.first?.score ?? -.infinity) < best.score - 1 else { return nil }
        return best.word
    }

    func multilingualCorrection(
        for context: WordContext,
        tapPoints: [CGPoint]?,
        keyMap: KeyboardKeyMap?,
        precomputedPrediction: EnglishPredictor.Prediction? = nil
    ) -> String? {
        let language = context.language
        let raw = context.prefix
        guard context.canCorrect, (1...28).contains(raw.count) else { return nil }
        if userDictionary.contains(raw, language: language) { return nil }

        let lower = language.lowercased(raw)
        if userDictionary.contains(lower, language: language) { return nil }
        guard raw.allSatisfy({ language.isLanguageLetter($0) }) else { return nil }

        let (lexicon, model) = activeModels(for: language)
        let tuning = MultilingualTuning.forLanguage(language)
        let prediction = precomputedPrediction ?? Self.computeMultilingualPrediction(for: context, lexicon: lexicon, model: model)
        let activeTaps = tapPoints?.count == raw.count ? tapPoints : nil

        let deliberate = language.hasCase && raw != lower && !context.surrounding.atSentenceStart
            || context.surrounding.recentWords.contains(lower)
        if !deliberate, let word = language.everydayMisspellings[lower] {
            let styled = context.styled(word)
            return styled == raw ? nil : styled
        }

        // 1. Diacritic, hamza, elision, or German noun capitalization restoration (includes 1-char pairs like a->à, e->è/é).
        let restoration = diacriticOrCaseRestoration(
            raw: raw, lower: lower, context: context,
            lexicon: lexicon, model: model, prediction: prediction, tuning: tuning
        )
        if let autoRestore = restoration.auto {
            var restored = autoRestore
            let restoredLower = language.lowercased(autoRestore)
            // "ارد" is the rare "آرد" without its accent, but more likely "دارد" with a letter missing.
            if raw.count >= 3, lexicon.commonWords[lower] == nil, language.substitutions[lower] == nil,
               language.ambiguousDiacriticPairs[lower] == nil,
               (lexicon.commonWords[restoredLower] ?? .max) >= tuning.editOverAccentRank,
               let edit = multilingualEditCandidates(for: lower, context: context, lexicon: lexicon, model: model,
                                                     prediction: prediction, tuning: tuning, checkerGuesses: []).first,
               edit.word != restoredLower, lexicon.alphabet.fold(edit.word) != lower,
               edit.score > tuning.editOverAccentMargin
                + Self.wordLanguageScore(restoredLower, lexicon: lexicon, model: model,
                                         surrounding: context.surrounding, prediction: prediction) {
                restored = edit.display
            }
            let styled = context.styled(restored)
            if styled != raw { return styled }
        }
        guard raw.count >= 2 else { return nil }

        // 2. If word is already valid, only replace on strong tap-position evidence, OR when
        // an obscure non-common spelling (absent from top 12k) is 1 edit away from a very common word.
        let isCommon = lexicon.commonWords[lower] != nil
        // The rare end of a vocabulary includes misspellings. The system dictionary can tell.
        let checkerGuesses = isCommon ? nil : multilingualCheckerGuesses(for: lower, language: language)
        func misspelling(over slip: String?) -> String? {
            guard !isCommon, !deliberate, lower.count >= 5, let checkerGuesses,
                  let prediction = prediction ?? lexicon.predictor?.unconditioned else { return nil }
            return self.misspelling(of: lower, guesses: checkerGuesses,
                                    isVerified: hasWorkingSpellChecker(for: language), slip: slip, language: language,
                                    surrounding: context.surrounding, prediction: prediction, model: model)?.word
        }
        let isValid = isCommon || isValidMultilingualWord(lower, language: language, lexicon: lexicon)
        if isValid {
            if hasWorkingSpellChecker(for: language), let word = misspelling(over: nil) {
                let styled = context.styled(lexicon.displayWord(for: word))
                return styled == raw ? nil : styled
            }
            guard raw == lower || !language.hasCase else { return nil }
            if let word = validWordRepair(lower, context: context, lexicon: lexicon, model: model, prediction: prediction,
                                          tuning: tuning, taps: activeTaps, map: keyMap,
                                          isRejected: checkerGuesses != nil && hasWorkingSpellChecker(for: language)) {
                let styled = context.styled(lexicon.displayWord(for: word))
                return styled == raw ? nil : styled
            }
            guard !deliberate else { return nil }
            return calibratedMultilingualMatch(lower, context: context, lexicon: lexicon, model: model,
                                               prediction: prediction, taps: activeTaps, map: keyMap, valid: true)
        }

        // Protect deliberate mid-sentence capitalized proper names.
        if language.hasCase && raw != lower && !context.surrounding.atSentenceStart {
            return nil
        }

        // 3. Tap-position near-miss decoding for misspellings (handles multi-slip near misses!).
        let tapCandidates = multilingualTapMatches(
            for: lower, context: context, lexicon: lexicon, model: model,
            prediction: prediction, tapPoints: activeTaps, keyMap: keyMap
        )

        // 4. Single-edit + transposition + spell-checker recovery.
        let edits = multilingualEditCandidates(
            for: lower, context: context, lexicon: lexicon, model: model,
            prediction: prediction, tuning: tuning, checkerGuesses: checkerGuesses ?? []
        )

        // The dictionary knows far more German nouns than the vocabulary, but only with their capital.
        if tuning.restoreLexiconCapitalization, raw == lower, lower.count >= 5,
           checkerGuesses != nil, hasWorkingSpellChecker(for: language) {
            let noun = language.capitalizedFirst(lower)
            let rival = max(tapCandidates.first?.score ?? -.infinity, edits.first?.score ?? -.infinity)
            let literal = Self.wordLanguageScore(lower, lexicon: lexicon, model: model,
                                                 surrounding: context.surrounding, prediction: prediction)
            if rival < literal + tuning.dictionaryNounMargin,
               multilingualCheckerGuesses(for: noun, language: language) == nil { return context.styled(noun) }
        }

        // Compare best tap-position match against best edit match.
        if let bestTap = tapCandidates.first,
           tapCandidates.count == 1 || bestTap.score > tapCandidates[1].score + tuning.tapLeadMargin {
            let unknownFloor = lower.count == 2 ? -8.0 : -7.5 - Double(lower.count)
            if bestTap.score > unknownFloor {
                if let bestEdit = edits.first {
                    if bestTap.word == bestEdit.word || bestTap.score > bestEdit.score + 1.8 {
                        let styled = context.styled(lexicon.displayWord(for: bestTap.word))
                        return styled == raw ? nil : styled
                    }
                } else {
                    let styled = context.styled(lexicon.displayWord(for: bestTap.word))
                    return styled == raw ? nil : styled
                }
            }
        }

        // 5. A misspelling that no single slip explains.
        let nonLatinCleanTransposition = Self.isNonLatinLanguage(language)
            && edits.first.map { $0.cost <= 0.45 && lexicon.commonWords[$0.word] != nil } == true
        if !nonLatinCleanTransposition, let word = misspelling(over: edits.first?.word) {
            let styled = context.styled(lexicon.displayWord(for: word))
            return styled == raw ? nil : styled
        }

        // 6. Two slips. Reuse one vocabulary scan for both kinds of repair.
        let weakEdit = edits.first.map { $0.score < tuning.weakEditScore } ?? true
        let tryStructural = !deliberate && weakEdit && context.atEnd && activeTaps != nil && keyMap != nil
        var candidates = [String]()
        var twoSubstitutions: (word: String, score: Double)?
        func scanTwoSlips() {
            guard (5...18).contains(lower.count) else { return }
            var runnerUp = -Double.infinity
            lexicon.forEachSimilarSpelling(to: lower) { candidate in
                if tryStructural { candidates.append(candidate) }
                guard let cost = Self.twoEditCost(lower, candidate, alphabet: lexicon.alphabet),
                      cost <= tuning.maxTwoSlipCost else { return }
                let score = Self.wordLanguageScore(
                    candidate, lexicon: lexicon, model: model,
                    surrounding: context.surrounding, prediction: prediction
                ) - tuning.twoSlipWeight * cost
                if score > twoSubstitutions?.score ?? -.infinity {
                    runnerUp = twoSubstitutions?.score ?? -.infinity
                    twoSubstitutions = (candidate, score)
                } else if score > runnerUp {
                    runnerUp = score
                }
            }
            if let winner = twoSubstitutions,
               winner.score <= max(runnerUp + tuning.twoSubstitutionLead, tuning.twoSubstitutionFloor) {
                twoSubstitutions = nil
            }
        }
        func structural() -> (word: String, score: Double)? {
            guard !candidates.isEmpty else { return nil }
            return structuralRepair(lower, candidates: candidates, context: context, lexicon: lexicon, model: model,
                                    prediction: prediction, tuning: tuning, taps: activeTaps, map: keyMap)
        }

        if let bestEdit = edits.first, bestEdit.cost <= tuning.maxSingleEditCost {
            // Avoid guessing between two nearly tied rare words on 2-letter inputs.
            if lower.count == 2 && (lexicon.commonWords[bestEdit.word] ?? .max) > 250 {
                return nil
            }
            var word = Self.canonicalizeNonLatinWinner(
                bestEdit.word, display: bestEdit.display, language: language, lexicon: lexicon
            )
            // "Cuarando" is one letter from "curando", but "guardando" can suit the sentence better.
            if tryStructural {
                scanTwoSlips()
                if let repair = [twoSubstitutions, structural()].compactMap({ $0 }).max(by: { $0.score < $1.score }),
                   repair.score > bestEdit.score + tuning.twoSlipOverEditMargin {
                    word = Self.canonicalizeNonLatinWinner(
                        repair.word, display: lexicon.displayWord(for: repair.word), language: language, lexicon: lexicon
                    )
                }
            }
            let styled = context.styled(word)
            return styled == raw ? nil : styled
        }

        // 7. Missing-space / bottom-row-key bigram split.
        if let split = multilingualBigramSplit(for: lower, lexicon: lexicon, model: model, surrounding: context.surrounding) {
            let styled = context.styled(split)
            return styled == raw ? nil : styled
        }

        scanTwoSlips()
        if let twoSubstitutions {
            let styled = context.styled(lexicon.displayWord(for: twoSubstitutions.word))
            return styled == raw ? nil : styled
        }

        guard !deliberate else { return nil }
        if let adjusted = calibratedMultilingualMatch(lower, context: context, lexicon: lexicon, model: model,
                                                       prediction: prediction, taps: activeTaps, map: keyMap, valid: false) {
            return adjusted
        }
        return structural().map { context.styled(lexicon.displayWord(for: $0.word)) }
    }

    func multilingualSuggestions(
        for context: WordContext,
        autoCorrect: Bool,
        tapPoints: [CGPoint]? = nil,
        keyMap: KeyboardKeyMap? = nil,
        precomputedPrediction: EnglishPredictor.Prediction? = nil
    ) -> Suggestions {
        clearPreview()
        let language = context.language
        let (lexicon, model) = activeModels(for: language)
        let tuning = MultilingualTuning.forLanguage(language)
        let prediction = precomputedPrediction ?? Self.computeMultilingualPrediction(for: context, lexicon: lexicon, model: model)
        let raw = context.prefix

        let learned = (phraseLearning?.suggestions(for: context) ?? []).map { phrase in
            phrase.split(separator: " ").map {
                userDictionary.canonicalWord(for: String($0)) ?? lexicon.displayWord(for: String($0))
            }.joined(separator: " ")
        }

        // Next-word predictions when starting a new word.
        if raw.isEmpty {
            var predicted = [String]()
            var seen = Set<String>()
            func add(_ word: String) {
                let key = language.lowercased(word)
                guard predicted.count < 3, !key.isEmpty, seen.insert(key).inserted else { return }
                predicted.append(lexicon.displayWord(for: key))
            }
            for item in learned { add(item) }
            if model.isLoaded || prediction != nil {
                let phrases = model.isLoaded ? model.nextWordPredictions(in: context.surrounding, limit: 16) : []
                let neural = prediction?.mostLikely(limit: 20) ?? []
                var scored = [String: Double]()
                for w in phrases + neural {
                    let lower = language.lowercased(w)
                    guard scored[lower] == nil else { continue }
                    if !context.surrounding.afterClauseBreak && lower == context.surrounding.previous1 { continue }
                    let fit = model.isLoaded ? model.contextualFit(for: lower, in: context.surrounding) : 0
                    if let prediction {
                        scored[lower] = prediction.continuationScore(
                            lower, rank: lexicon.commonWords[lower], fit: fit,
                            context: context.surrounding, contextModel: model
                        )
                    } else {
                        scored[lower] = fit - 0.15 * log(Double((lexicon.commonWords[lower] ?? 20_000) + 10))
                    }
                }
                for item in scored.sorted(by: { $0.value > $1.value }).prefix(6) {
                    add(item.key)
                }
            }
            for fallback in language.fallbackFollowing[context.previous] ?? [] {
                add(fallback)
            }
            // Fallback high-frequency starters from lexicon top entries.
            for entry in lexicon.entries.prefix(20) where predicted.count < 3 {
                add(lexicon.word(atOffset: entry.wordOffset, length: entry.wordLength))
            }
            return Suggestions(words: predicted.map(context.styled), autoCorrectIndex: nil)
        }

        let lower = language.lowercased(raw)
        let activeTaps = tapPoints?.count == raw.count ? tapPoints : nil
        let pending = autoCorrect
            ? context.phraseCorrection?.replacement
                ?? multilingualCorrection(for: context, tapPoints: activeTaps, keyMap: keyMap, precomputedPrediction: prediction)
            : nil

        if autoCorrect, context.phraseCorrection == nil, let activeTaps, let keyMap {
            rememberPreview(pending, context: context, taps: activeTaps, map: keyMap)
        }
        var words = [raw]
        var seenKeys = Set<String>([lower])
        func append(_ value: String) {
            let styled = context.styled(value)
            let key = language.lowercased(styled)
            guard words.count < 3, !styled.isEmpty, styled != raw else { return }
            guard seenKeys.insert(key).inserted || (styled != raw && !words.contains(styled)) else { return }
            words.append(styled)
        }

        // Reserve a slot for the pending Space autocorrection so user-dictionary completions never hide it.
        if let phrase = context.phraseCorrection?.replacement, phrase == pending {
            // Both words already have their casing.
            words.append(phrase)
            seenKeys.insert(language.lowercased(phrase))
        } else if let pending, pending != raw {
            append(pending)
        }
        if let canonical = userDictionary.suggestedSpelling(for: raw, language: language), canonical != raw {
            append(canonical)
        }
        for match in userDictionary.completions(forPrefix: lower, language: language, limit: 2) {
            append(match)
        }

        // Offer diacritic / ambiguous-pair alternatives even when not auto-committing.
        let restoration = diacriticOrCaseRestoration(
            raw: raw, lower: lower, context: context,
            lexicon: lexicon, model: model, prediction: prediction, tuning: tuning
        )
        for alt in restoration.alternatives {
            append(alt)
        }
        for match in learned { append(match) }

        // Gather prefix completions from neural predictor, context model, and lexicon.
        var pool = [String: (display: String, score: Double)]()
        func addPool(_ display: String, penalty: Double = 0) {
            let candLower = language.lowercased(display)
            guard candLower != lower, !seenKeys.contains(candLower) else { return }
            let score = -Self.wordLanguageScore(
                candLower, lexicon: lexicon, model: model,
                surrounding: context.surrounding, prediction: prediction
            ) + penalty
            if pool[candLower] == nil || score < pool[candLower]!.score {
                pool[candLower] = (lexicon.displayWord(for: candLower), score)
            }
        }

        let lexMatches = lexicon.completions(forPrefix: lower, limit: 12)
        for match in lexMatches {
            addPool(match.word)
        }
        if model.isLoaded && context.surrounding.hasNeighborWords {
            for item in model.prefixPredictions(for: lower, in: context.surrounding, limit: 8) {
                addPool(item.word)
            }
        }
        if let prediction {
            for w in prediction.mostLikely(prefix: lower, limit: 12) {
                addPool(w)
            }
        }

        // Prefix typo repair & spelling alternatives when exact completions are sparse.
        if lower.count >= 3 && (lexMatches.count < 2 || !isValidMultilingualWord(lower, language: language, lexicon: lexicon)) {
            let foldedLower = lexicon.alphabet.fold(lower)
            for repair in lexicon.typoCompletions(for: lower, limit: 12, cost: { probe in
                guard probe.count >= foldedLower.count else { return nil }
                let head = String(probe.prefix(foldedLower.count))
                return Self.singleEditCost(foldedLower, head, alphabet: lexicon.alphabet, tuning: tuning)
            }) {
                addPool(repair.word, penalty: 1.4 + repair.cost)
            }
            if let activeTaps, let keyMap {
                for tap in multilingualTapMatches(for: lower, context: context, lexicon: lexicon, model: model,
                                                  prediction: prediction, tapPoints: activeTaps, keyMap: keyMap,
                                                  adjusted: calibration.isReady(for: language, map: keyMap)).prefix(2) {
                    addPool(lexicon.displayWord(for: tap.word), penalty: 1.1 + tap.cost)
                }
            }
            if let guesses = multilingualCheckerGuesses(for: lower, language: language) {
                for guess in guesses.prefix(4) {
                    addPool(guess, penalty: 1.8)
                }
            }
        }

        for item in pool.values.sorted(by: { ($0.score, $0.display) < ($1.score, $1.display) }) {
            append(item.display)
            if words.count >= 3 { break }
        }

        // System spell-checker partial completions fallback.
        if words.count < 3 {
            let range = NSRange(lower.startIndex..., in: lower)
            let sysMatches = checker.completions(forPartialWordRange: range, in: lower,
                                                 language: language.textCheckerLanguage) ?? []
            for m in sysMatches.prefix(6) {
                append(m)
                if words.count >= 3 { break }
            }
        }

        let autoCorrectIndex = pending.flatMap { word in
            words.dropFirst().firstIndex(of: word)
                ?? words.dropFirst().firstIndex(where: { language.lowercased($0) == language.lowercased(word) })
        }
        return Suggestions(words: words, autoCorrectIndex: autoCorrectIndex)
    }

    // MARK: - Non-Latin Language Rules (ru, uk, ar, fa, he, el)

    private static func isNonLatinLanguage(_ language: KeyboardLanguage) -> Bool {
        switch language {
        case .russian, .ukrainian, .arabic, .persian, .hebrew, .greek: true
        default: false
        }
    }

    private static let russianPrepositionalCues: Set<String> = ["о", "об", "обо", "в", "во", "на", "при"]
    private static let russianPrepositionalYo: [String: String] = [
        "нем": "нём", "моем": "моём", "твоем": "твоём", "своем": "своём"
    ]
    private static let russianYoExcluded: Set<String> = ["ето", "мерфи"]

    private static let arabicSentenceStartInna: [String: String] = [
        "انه": "إنه", "انها": "إنها", "انك": "إنك",
        "اني": "إني", "انني": "إنني", "انهم": "إنهم", "اننا": "إننا",
        "انكم": "إنكم", "انهن": "إنهن"
    ]
    private static let arabicInnaCues: Set<String> = ["قال", "قالت", "يقول", "تقول", "قالوا", "قل"]
    private static let arabicFirstPersonVerbCues: Set<String> = ["أنا", "أن", "ألا", "بألا", "لن", "كي", "لكي"]

    private static let hebrewSofitSwap: [Character: Character] = [
        "מ": "ם", "ם": "מ", "נ": "ן", "ן": "נ", "כ": "ך", "ך": "כ", "פ": "ף", "ף": "פ", "צ": "ץ", "ץ": "צ"
    ]

    /// Per-language diacritic/hamza/ё restoration rules for Russian, Ukrainian, Arabic, Persian, Hebrew, and Greek.
    private func nonLatinDiacriticRestoration(
        raw: String,
        lower: String,
        folded: String,
        context: WordContext,
        lexicon: SwipeLexicon,
        model: ContextLanguageModel,
        prediction: EnglishPredictor.Prediction?,
        tuning: MultilingualTuning
    ) -> (auto: String?, alternatives: [String])? {
        let language = context.language

        switch language {
        case .russian:
            if let prev = context.surrounding.previous1,
               Self.russianPrepositionalCues.contains(prev),
               let target = Self.russianPrepositionalYo[lower] {
                return (target, [target])
            }
            if language.ambiguousDiacriticPairs[lower] == nil,
               let sub = language.substitutions[lower],
               language.lowercased(sub) != lower || sub != raw {
                return (sub, [sub])
            }
            if lower == folded,
               language.ambiguousDiacriticPairs[lower] == nil,
               !Self.russianYoExcluded.contains(lower),
               let candidates = lexicon.foldedSpellings[folded], candidates.count == 1,
               let only = candidates.first {
                let onlyLower = language.lowercased(only)
                if onlyLower != lower,
                   onlyLower.replacingOccurrences(of: "ё", with: "е") == lower,
                   let rank = lexicon.commonWords[onlyLower], rank < 12_000 {
                    return (only, [only])
                }
            }
            return nil

        case .arabic:
            let afterSpeechVerb = context.surrounding.previous1.map { Self.arabicInnaCues.contains($0) } ?? false
            if lower == "ان" && afterSpeechVerb {
                return ("إن", ["إن"])
            }
            if let target = Self.arabicSentenceStartInna[lower],
               afterSpeechVerb || (context.surrounding.atSentenceStart && context.surrounding.next1 == nil) {
                return (target, [target])
            }
            if let prev = context.surrounding.previous1,
               Self.arabicFirstPersonVerbCues.contains(prev),
               lower.hasPrefix("ا"), !lower.hasPrefix("ال"), lower.count >= 3,
               let candidates = lexicon.foldedSpellings[folded] {
                let withAlefHamza = "أ" + lower.dropFirst()
                if candidates.contains(withAlefHamza), lexicon.commonWords[withAlefHamza] != nil {
                    return (withAlefHamza, [withAlefHamza])
                }
            }
            if language.ambiguousDiacriticPairs[lower] == nil,
               let sub = language.substitutions[lower],
               language.lowercased(sub) != lower || sub != raw {
                return (sub, [sub])
            }
            guard lower == folded,
                  language.ambiguousDiacriticPairs[lower] == nil,
                  let candidates = lexicon.foldedSpellings[folded], !candidates.isEmpty else {
                return nil
            }
            let bareRank = lexicon.commonWords[lower]
            let ranked = candidates.map { display -> (display: String, lower: String, score: Double) in
                let candLower = language.lowercased(display)
                let score = Self.wordLanguageScore(
                    candLower, lexicon: lexicon, model: model,
                    surrounding: context.surrounding, prediction: prediction
                )
                return (display, candLower, score)
            }.sorted { $0.score > $1.score }
            guard let best = ranked.first else { return nil }
            let bestRank = lexicon.commonWords[best.lower] ?? 20_000

            if bareRank == nil && !lexicon.containsSpelling(lower) && bestRank >= 12_000 {
                let edits = multilingualEditCandidates(
                    for: lower, context: context, lexicon: lexicon, model: model,
                    prediction: prediction, tuning: tuning, checkerGuesses: []
                )
                if let bestEdit = edits.first, bestEdit.word != best.lower,
                   let editRank = lexicon.commonWords[bestEdit.word], editRank < 1_000,
                   bestEdit.score > best.score + 1.0 {
                    return (nil, ranked.map(\.display))
                }
            }
            if let bareRank, bareRank <= bestRank,
               Self.arabicDiffersOnlyByDistinctKeys(lower, best.lower) {
                return (nil, ranked.map(\.display))
            }
            return nil

        case .persian:
            if language.ambiguousDiacriticPairs[lower] == nil,
               let sub = language.substitutions[lower],
               language.lowercased(sub) != lower || sub != raw {
                return (sub, [sub])
            }
            return nil

        case .greek, .ukrainian:
            if language.ambiguousDiacriticPairs[lower] == nil,
               let sub = language.substitutions[lower],
               language.lowercased(sub) != lower || sub != raw {
                return (sub, [sub])
            }
            return nil

        default:
            return nil
        }
    }

    private static func arabicDiffersOnlyByDistinctKeys(_ bare: String, _ candidate: String) -> Bool {
        let a = Array(bare), b = Array(candidate)
        guard a.count == b.count else { return false }
        var sawDistinct = false
        for i in 0..<a.count where a[i] != b[i] {
            if (a[i] == "ه" && b[i] == "ة") || (a[i] == "ي" && b[i] == "ى") {
                sawDistinct = true
            } else {
                return false
            }
        }
        return sawDistinct
    }

    /// Log-scale edit penalty for non-Latin scripts so transpositions, omissions, and adjacent
    /// substitutions aren't overridden by arbitrary non-doubled extra-letter deletions.
    private static func nonLatinEditPenalty(
        typed: String,
        candidate: String,
        baseCost: Double,
        isCommon: Bool,
        alphabet: KeyboardAlphabet
    ) -> Double {
        let rarePenalty = isCommon ? 0.0 : 1.50
        let a = Array(typed)
        let b = Array(candidate)
        if a.count == b.count {
            if baseCost <= 0.15 { return 0.25 + rarePenalty }
            if baseCost <= 0.25 { return 0.85 + rarePenalty }
            if abs(baseCost - 0.42) < 0.01 { return 0.55 + rarePenalty }
            return 1.80 * baseCost + rarePenalty
        }
        if a.count + 1 == b.count {
            let isEdge = a.first != b.first || a.last != b.last
            return (isEdge ? 1.55 : 1.45) + rarePenalty
        }
        if a.count == b.count + 1 {
            if baseCost <= 0.55 { return 0.85 + rarePenalty }
            let isInitial = a.first != b.first
            let base = baseCost <= 1.25 ? 2.55 : 4.20
            return base + (isInitial ? 0.45 : 0.0) + rarePenalty
        }
        return 1.65 * baseCost + rarePenalty
    }

    /// Canonicalizes unambiguous Russian ё spellings when an edit recovers the OpenSubtitles lazy-е form.
    private static func canonicalizeNonLatinWinner(
        _ word: String,
        display: String,
        language: KeyboardLanguage,
        lexicon: SwipeLexicon
    ) -> String {
        guard language == .russian else { return display }
        if language.ambiguousDiacriticPairs[word] == nil,
           let sub = language.substitutions[word] {
            return sub
        }
        if language.ambiguousDiacriticPairs[word] == nil,
           !russianYoExcluded.contains(word),
           let candidates = lexicon.foldedSpellings[word], candidates.count == 1,
           let only = candidates.first {
            let onlyLower = language.lowercased(only)
            if onlyLower.replacingOccurrences(of: "ё", with: "е") == word,
               let rank = lexicon.commonWords[onlyLower], rank < 12_000 {
                return only
            }
        }
        return display
    }

    // MARK: - Diacritic-Heavy Latin Language Helpers (vi, tr, pl, cs, ro)

    private static func isDiacriticLatin(_ language: KeyboardLanguage) -> Bool {
        switch language {
        case .vietnamese, .turkish, .polish, .czech, .romanian: true
        default: false
        }
    }

    @MainActor
    private static var vietnameseFullFoldedCache: (commonCount: Int, entriesCount: Int, map: [String: [String]])?

    @MainActor
    private static func foldedRestorationCandidates(
        for folded: String,
        language: KeyboardLanguage,
        lexicon: SwipeLexicon
    ) -> [String]? {
        if language == .vietnamese {
            let commonCount = lexicon.commonWords.count
            let entriesCount = lexicon.entries.count
            if vietnameseFullFoldedCache?.commonCount != commonCount
                || vietnameseFullFoldedCache?.entriesCount != entriesCount {
                let alphabet = lexicon.alphabet
                var map = [String: [String]]()
                for (word, _) in lexicon.commonWords.sorted(by: { $0.value < $1.value }) {
                    let key = alphabet.fold(word)
                    if key != word && !key.isEmpty {
                        map[key, default: []].append(lexicon.canonicalForms[word] ?? word)
                    }
                }
                vietnameseFullFoldedCache = (commonCount, entriesCount, map)
            }
            if let full = vietnameseFullFoldedCache?.map[folded], !full.isEmpty {
                return full
            }
        }
        return lexicon.foldedSpellings[folded]
    }

    private static func diacriticLatinMargin(
        language: KeyboardLanguage,
        lower: String,
        bareRank: Int?,
        bestLower: String,
        bestRank: Int,
        model: ContextLanguageModel,
        surrounding: SurroundingContext,
        tuning: MultilingualTuning
    ) -> Double {
        switch language {
        case .vietnamese:
            guard let bareRank else { return tuning.ambiguousDiacriticMargin }
            if bareRank >= 4_500 { return 1.00 }
            let fitBare = model.isLoaded ? model.contextualFit(for: lower, in: surrounding) : 0
            let fitBest = model.isLoaded ? model.contextualFit(for: bestLower, in: surrounding) : 0
            if fitBare > 0 && fitBest <= fitBare + 1.0 { return 3.2 }
            if fitBest < 1.5 {
                return bestRank * 14 < bareRank ? 2.05 : 2.95
            }
            if bareRank < 500 { return 2.40 }
            return bestRank * 10 < bareRank ? 1.45 : 1.65

        case .romanian:
            if let bareRank, bestRank < bareRank {
                if romanianHasStrongNonFinalDiacritic(lower, bestLower) && bareRank >= 300 {
                    return (lower.count >= 4 && bestRank * 2 < bareRank) ? -0.25 : 0.40
                }
                if !romanianDiffersOnlyInFinalA(lower, bestLower) {
                    if bareRank >= 6_000 { return 0.40 }
                    if bareRank >= 800 { return 1.45 }
                }
            }
            if romanianDiffersOnlyInFinalA(lower, bestLower) {
                if let bareRank, bareRank >= 3_000 && bestRank * 4 < bareRank {
                    return 1.25
                }
                return 1.70
            }
            return (bareRank != nil && bareRank! >= 1_500 && bestRank * 4 < bareRank!)
                ? max(0.85, tuning.ambiguousDiacriticMargin - 0.45)
                : tuning.ambiguousDiacriticMargin

        default:
            return (bareRank != nil && bareRank! >= 1_500 && bestRank * 4 < bareRank!)
                ? max(0.85, tuning.ambiguousDiacriticMargin - 0.45)
                : tuning.ambiguousDiacriticMargin
        }
    }

    private static func romanianDiffersOnlyInFinalA(_ bare: String, _ accented: String) -> Bool {
        guard bare.count == accented.count, bare.last == "a", accented.last == "ă" else { return false }
        return bare.dropLast() == accented.dropLast()
    }

    private static func romanianHasStrongNonFinalDiacritic(_ bare: String, _ accented: String) -> Bool {
        guard bare.count >= 2 else { return false }
        return accented.contains(where: { $0 == "ș" || $0 == "ț" || $0 == "î" })
    }

    private static let turkishFrontHarmonyLoanwords: Set<String> = [
        "saat", "hayal", "kalp", "harf", "alkol", "sembol", "rol", "gol", "normal", "kontrol",
        "otel", "ideal", "terminal", "dikkat", "hakikat", "seyahat", "misal", "ihlal", "ihtimal",
        "festival", "lokal", "moral", "oval", "sosyal", "kabul", "usul", "meşgul", "resul",
        "kemal", "helal", "petrol", "alkollü", "hal", "mahsul", "meçhul"
    ]

    private static let turkishInterrogativeBackI: [String: String] = [
        "mi": "mı", "misin": "mısın", "misiniz": "mısınız", "miyim": "mıyım", "miyiz": "mıyız",
        "miydi": "mıydı", "miydim": "mıydım", "miydin": "mıydın", "miydik": "mıydık",
        "miydiniz": "mıydınız", "miymiş": "mıymış"
    ]

    private static let turkishInterrogativeFrontU: [String: String] = [
        "mu": "mü", "musun": "müsün", "musunuz": "müsünüz", "muyum": "müyüm", "muyuz": "müyüz",
        "muydu": "müydü", "muydum": "müydüm", "muydun": "müydün", "muyduk": "müydük",
        "muydunuz": "müydünüz", "muymuş": "müymüş"
    ]

    /// Restores Turkish 4-way vowel harmony on bare ASCII interrogative clitics (mi->mı, mu->mü)
    /// using the last vowel of the immediately preceding word.
    private static func turkishInterrogativeHarmony(
        lower: String,
        previous: String?,
        lexicon: SwipeLexicon
    ) -> String? {
        guard let previous, !previous.isEmpty else { return nil }
        let prevLower = KeyboardLanguage.turkish.lowercased(previous)
        if turkishFrontHarmonyLoanwords.contains(prevLower) { return nil }
        guard let lastVowel = prevLower.last(where: { "aeıioöuüâîû".contains($0) }) else { return nil }
        if (lastVowel == "a" || lastVowel == "ı"), let back = turkishInterrogativeBackI[lower],
           lexicon.commonWords[back] != nil || lexicon.containsSpelling(back) {
            return back
        }
        if (lastVowel == "ö" || lastVowel == "ü"), let front = turkishInterrogativeFrontU[lower],
           lexicon.commonWords[front] != nil || lexicon.containsSpelling(front) {
            return front
        }
        return nil
    }
}
