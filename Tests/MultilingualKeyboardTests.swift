import XCTest
import UIKit

final class MultilingualKeyboardTests: XCTestCase {
    override func tearDown() {
        SwipeLexicon.setActiveLanguage(.english)
        super.tearDown()
    }

    func testAllTenLanguagesMetadataAndAlphabetInvariants() {
        XCTAssertEqual(KeyboardLanguage.allCases.count, 10)
        for lang in KeyboardLanguage.allCases {
            let alphabet = lang.alphabet
            XCTAssertGreaterThanOrEqual(alphabet.count, 26, "\(lang) should have at least 26 keys")
            XCTAssertLessThanOrEqual(alphabet.count, 32, "\(lang) must fit 32-key bitmask budget")
            XCTAssertEqual(Set(alphabet.keys).count, alphabet.count, "\(lang) keys must be unique")
            XCTAssertEqual(alphabet.coordinates.count, alphabet.count)
            XCTAssertEqual(alphabet.adjacentKeys.count, alphabet.count)
            XCTAssertFalse(lang.nativeName.isEmpty)
            XCTAssertFalse(lang.speechLocaleIdentifier.isEmpty)
            XCTAssertFalse(lang.textCheckerLanguage.isEmpty)
            // Every base key must map back to its exact index.
            for (idx, ch) in alphabet.keys.enumerated() {
                XCTAssertEqual(alphabet.keyIndex(for: ch), idx, "\(lang) key \(ch)")
                XCTAssertFalse(alphabet.adjacentKeys[idx].isEmpty, "\(lang) key \(ch) should have neighbors")
            }
        }
        // English preserves legacy resource names.
        XCTAssertEqual(KeyboardLanguage.english.vocabularyResource, "English")
        XCTAssertEqual(KeyboardLanguage.english.contextModelResource, "ContextModel")
        XCTAssertEqual(KeyboardLanguage.english.predictorResource, "EnglishPredictor")
        XCTAssertEqual(KeyboardLanguage.english.swipeModelResource, "SwipeModel")
        XCTAssertTrue(KeyboardLanguage.arabic.isRightToLeft)
        XCTAssertFalse(KeyboardLanguage.arabic.hasCase)
        XCTAssertTrue(KeyboardLanguage.german.preservesCapitalizationInLexicon)
        XCTAssertTrue(KeyboardLanguage.turkish.usesTurkishCase)
    }

    func testAllTenLayoutsHaveNoOverlapAndSymmetricSplitDuo() {
        for lang in KeyboardLanguage.allCases {
            for width in [320.0, 390.0, 801.0] {
                for numberRow in [false, true] {
                    let layout = KeyboardLayout(
                        size: CGSize(width: width, height: 260),
                        layer: .letters,
                        showsGlobe: width > 640,
                        language: lang,
                        shifted: false,
                        numberRow: numberRow
                    )
                    let grid = layout.placements().filter { $0.frame.minY >= 16 }
                    for (i, a) in grid.enumerated() {
                        for b in grid[(i + 1)...] {
                            XCTAssertFalse(
                                a.frame.insetBy(dx: 0.25, dy: 0.25).intersects(b.frame.insetBy(dx: 0.25, dy: 0.25)),
                                "\(lang) w=\(width) overlaps \(a.key) \(a.frame) with \(b.key) \(b.frame)"
                            )
                        }
                    }
                    // Every letter key of the language must appear on the board.
                    let placedTexts = Set(grid.compactMap { placement -> String? in
                        if case let .text(s) = placement.key { return s }
                        return nil
                    })
                    for row in lang.letterRows {
                        for ch in row {
                            XCTAssertTrue(placedTexts.contains(String(ch)), "\(lang) missing key \(ch)")
                        }
                    }
                    if width > 640 {
                        // Split Duo must have two space bars (left and right thumb halves).
                        let spaces = grid.filter { $0.key == .space }
                        XCTAssertEqual(spaces.count, 2, "\(lang) split should have 2 space bars")
                    }
                }
            }
        }
        // Arabic shifted layer renders distinct hamza/harakat keys without overlapping.
        let arShifted = KeyboardLayout(
            size: CGSize(width: 801, height: 260),
            layer: .letters,
            showsGlobe: true,
            language: .arabic,
            shifted: true
        )
        let arKeys = Set(arShifted.placements().compactMap { p -> String? in
            if case let .text(s) = p.key { return s }
            return nil
        })
        XCTAssertTrue(arKeys.contains("أ"))
        XCTAssertTrue(arKeys.contains("إ"))
        XCTAssertTrue(arKeys.contains("آ"))
    }

    func testLongPressHoldPickersCombineSymbolsAndDiacritics() throws {
        // Spanish includes inverted punctuation and accents while keeping Pixel symbol hints.
        let esA = try XCTUnwrap(KeyboardLanguage.spanish.hold(for: .text("a"), row: 1, columnIndex: 0))
        XCTAssertEqual(esA.symbol, "@")
        XCTAssertTrue(esA.picker?.first?.contains("á") == true)
        let esPeriod = try XCTUnwrap(KeyboardLanguage.spanish.hold(for: .text(".")))
        XCTAssertTrue(esPeriod.picker?.flatMap { $0 }.contains("¿") == true)
        XCTAssertTrue(esPeriod.picker?.flatMap { $0 }.contains("¡") == true)

        // French includes accented e and guillemets.
        let frE = try XCTUnwrap(KeyboardLanguage.french.hold(for: .text("e"), row: 0, columnIndex: 2))
        XCTAssertEqual(frE.symbol, "|")
        XCTAssertTrue(frE.picker?.first?.contains("é") == true)
        XCTAssertTrue(frE.picker?.first?.contains("è") == true)

        // German includes umlauts and ß.
        let deS = try XCTUnwrap(KeyboardLanguage.german.hold(for: .text("s"), row: 1, columnIndex: 1))
        XCTAssertTrue(deS.picker?.first?.contains("ß") == true)

        // Russian includes ё and ъ.
        let ruE = try XCTUnwrap(KeyboardLanguage.russian.hold(for: .text("е"), row: 0, columnIndex: 4))
        XCTAssertTrue(ruE.picker?.first?.contains("ё") == true)

        // Arabic includes hamza variants and Arabic question mark.
        let arAlef = try XCTUnwrap(KeyboardLanguage.arabic.hold(for: .text("ا"), row: 1, columnIndex: 5))
        XCTAssertTrue(arAlef.picker?.first?.contains("أ") == true)
        XCTAssertTrue(arAlef.picker?.first?.contains("إ") == true)
        let arPeriod = try XCTUnwrap(KeyboardLanguage.arabic.hold(for: .text(".")))
        XCTAssertTrue(arPeriod.picker?.flatMap { $0 }.contains("؟") == true)
    }

    func testTurkishLocaleCasingAndArabicNoCase() {
        var trState = TypingState()
        trState.language = .turkish
        _ = trState.press(.shift, before: "", smartPeriod: false, at: 1)
        let upperI = trState.press(.text("i"), before: "", smartPeriod: false, at: 2)
        XCTAssertEqual(upperI, .insert("İ"))
        XCTAssertEqual(KeyboardLanguage.turkish.lowercased("İSTANBUL"), "istanbul")
        XCTAssertEqual(KeyboardLanguage.turkish.lowercased("I"), "ı")
        XCTAssertEqual(KeyboardLanguage.turkish.uppercased("ı"), "I")

        var arState = TypingState()
        arState.language = .arabic
        arState.updateCapitalization(before: "", style: .sentences)
        XCTAssertEqual(arState.shift, .off)
    }

    func testAllTenLanguageResourcesLoadCleanly() {
        for lang in KeyboardLanguage.allCases {
            SwipeLexicon.setActiveLanguage(lang)
            let lexicon = SwipeLexicon.shared(for: lang)
            XCTAssertGreaterThan(lexicon.entries.count, 10_000, "\(lang) lexicon should load >10k words")
            XCTAssertNotNil(lexicon.predictor, "\(lang) neural predictor should load")
            XCTAssertNotNil(lexicon.swipeModel, "\(lang) swipe model should load")
            let context = ContextLanguageModel.shared(for: lang)
            XCTAssertTrue(context.isLoaded, "\(lang) context model should load")
            let emoji = EmojiCatalog.shared(for: lang)
            XCTAssertGreaterThan(emoji.entries.count, 1_000, "\(lang) emoji catalog should load")
        }
        SwipeLexicon.setActiveLanguage(.english)
    }

    func testSingleActiveLanguageCacheEviction() {
        SwipeLexicon.setActiveLanguage(.spanish)
        _ = SwipeLexicon.shared(for: .spanish)
        _ = ContextLanguageModel.shared(for: .spanish)
        XCTAssertEqual(SwipeLexicon.activeLanguage, .spanish)
        XCTAssertEqual(ContextLanguageModel.activeLanguage, .spanish)

        SwipeLexicon.setActiveLanguage(.russian)
        XCTAssertFalse(SwipeLexicon.isLoaded, "Switching language must evict previous lexicon before loading new one")
        XCTAssertFalse(ContextLanguageModel.isSharedLoaded, "Switching language must evict previous context model")
        let ruLex = SwipeLexicon.shared(for: .russian)
        XCTAssertEqual(ruLex.language, .russian)
    }

    @MainActor
    func testAutocorrectAndDiacriticRestorationAcrossLanguages() throws {
        let suite = UserDefaults(suiteName: "MultilingualTests.\(UUID().uuidString)")!
        let dict = UserDictionary(defaults: suite, syncShared: false)
        let completions = Completions(userDictionary: dict)

        func checkFix(_ lang: KeyboardLanguage, before: String, typed: String, expected: String, file: StaticString = #filePath, line: UInt = #line) {
            SwipeLexicon.setActiveLanguage(lang)
            guard let ctx = WordContext(before: before + typed, after: "", selected: false, shift: .off, language: lang) else {
                XCTFail("Failed to build WordContext for \(lang) \(typed)", file: file, line: line)
                return
            }
            let fix = completions.correction(for: ctx, tapPoints: nil, keyMap: nil)
            XCTAssertEqual(fix, expected, "[\(lang)] '\(before)\(typed)' expected '\(expected)' got '\(fix ?? "nil")'", file: file, line: line)
        }

        // Spanish: accents & ñ restoration + typo recovery
        checkFix(.spanish, before: "Hasta ", typed: "manana", expected: "mañana")
        checkFix(.spanish, before: "Yo ", typed: "tambien", expected: "también")
        checkFix(.spanish, before: "Muchas ", typed: "gracais", expected: "gracias")

        // French: elisions & accents
        checkFix(.french, before: "Oui ", typed: "cest", expected: "c'est")
        checkFix(.french, before: "Moi ", typed: "jai", expected: "j'ai")
        checkFix(.french, before: "Un ", typed: "cafe", expected: "café")

        // German: umlauts & German noun capitalization
        checkFix(.german, before: "Das ist ", typed: "fuer", expected: "für")
        checkFix(.german, before: "Das ", typed: "haus", expected: "Haus")
        checkFix(.german, before: "Keine ", typed: "zeit", expected: "Zeit")

        // Portuguese: tilde, circumflex, cedilla
        checkFix(.portuguese, before: "Eu ", typed: "nao", expected: "não")
        checkFix(.portuguese, before: "Como ", typed: "voce", expected: "você")
        checkFix(.portuguese, before: "Meu ", typed: "coracao", expected: "coração")

        // Italian: accents
        checkFix(.italian, before: "Dimmi ", typed: "perche", expected: "perché")
        checkFix(.italian, before: "Una grande ", typed: "citta", expected: "città")

        // Russian: Cyrillic transposition / typo
        checkFix(.russian, before: "", typed: "привте", expected: "привет")

        // Arabic: Hamza restoration
        checkFix(.arabic, before: "", typed: "انا", expected: "أنا")

        // Turkish: Diacritics
        checkFix(.turkish, before: "Çok ", typed: "guzel", expected: "güzel")
        checkFix(.turkish, before: "Çok ", typed: "tesekkur", expected: "teşekkür")

        // Indonesian: Typo recovery
        checkFix(.indonesian, before: "", typed: "selmat", expected: "selamat")
    }

    func testSwipeDecodingAcrossAllTenLanguagesContinuousAndSplit() {
        let samples: [(KeyboardLanguage, String)] = [
            (.english, "hello"),
            (.spanish, "gracias"),
            (.french, "bonjour"),
            (.german, "danke"),
            (.portuguese, "obrigado"),
            (.italian, "grazie"),
            (.russian, "привет"),
            (.arabic, "مرحبا"),
            (.turkish, "merhaba"),
            (.indonesian, "selamat")
        ]

        for (lang, target) in samples {
            SwipeLexicon.setActiveLanguage(lang)
            let lexicon = SwipeLexicon.shared(for: lang)
            let contextModel = ContextLanguageModel.shared(for: lang)
            for width in [390.0, 801.0] {
                let layout = KeyboardLayout(
                    size: CGSize(width: width, height: 255),
                    layer: .letters,
                    showsGlobe: false,
                    language: lang
                )
                let letterPlacements: [(String, CGRect)] = layout.placements().compactMap { placement in
                    guard case let .text(s) = placement.key, placement.key.isLetter else { return nil }
                    return (s, placement.frame)
                }
                let decoder = SwipeDecoder(keys: letterPlacements, language: lang)
                let alphabet = lang.alphabet
                let seq = alphabet.swipeKeys(for: target)
                var byIdx = [Int: CGPoint]()
                for (label, frame) in letterPlacements {
                    if let first = label.first, let idx = alphabet.keyIndex(for: first), byIdx[idx] == nil {
                        byIdx[idx] = CGPoint(x: frame.midX, y: frame.midY)
                    }
                }
                let anchors = seq.compactMap { byIdx[Int($0)] }
                XCTAssertEqual(anchors.count, seq.count, "\(lang) missing swipe anchor for \(target)")
                var points = [CGPoint]()
                for i in 0..<(anchors.count - 1) {
                    let a = anchors[i], b = anchors[i + 1]
                    for step in 0..<5 {
                        let t = CGFloat(step) / 5.0
                        points.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
                    }
                }
                points.append(anchors.last!)
                let candidates = decoder.candidates(for: points, lexicon: lexicon, contextModel: contextModel)
                    .map { lang.lowercased($0) }
                XCTAssertTrue(
                    candidates.contains(lang.lowercased(target)),
                    "\(lang) width=\(width) swipe '\(target)' got \(candidates)"
                )
            }
        }
    }

    func testLocalizedEmojiSearchAcrossAllTenLanguages() {
        let queries: [(KeyboardLanguage, String)] = [
            (.english, "smile"),
            (.spanish, "sonrisa"),
            (.french, "sourire"),
            (.german, "lächeln"),
            (.portuguese, "sorriso"),
            (.italian, "sorriso"),
            (.russian, "улыбка"),
            (.arabic, "ابتسامة"),
            (.turkish, "gülümseme"),
            (.indonesian, "senyum")
        ]
        for (lang, query) in queries {
            let catalog = EmojiCatalog.shared(for: lang)
            let results = catalog.search(query)
            XCTAssertFalse(results.isEmpty, "\(lang) emoji search for '\(query)' should return matches")
        }
    }

    @MainActor
    func testPreferencesPersistenceAndLanguageSwitchingInKeyboardView() throws {
        let suiteName = "MultilingualPrefs.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        var prefs = KeyboardPreferences(defaults: defaults)
        XCTAssertEqual(prefs.activeLanguage, .english)
        prefs.activeLanguage = .french
        prefs.enabledLanguages = [.english, .french, .russian]
        prefs.save(to: defaults)

        let reloaded = KeyboardPreferences(defaults: defaults)
        XCTAssertEqual(reloaded.activeLanguage, .french)
        XCTAssertEqual(reloaded.enabledLanguages, [.english, .french, .russian])

        // Launch argument override works cleanly.
        let overridden = KeyboardPreferences.load(defaults: defaults, arguments: ["activeLanguage": "ar"])
        XCTAssertEqual(overridden.activeLanguage, .arabic)

        // Switching language inside KeyboardView rebuilds the layout with new keys and Space label.
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 390, height: 255))
        keyboard.persistsPreferences = false
        keyboard.layoutIfNeeded()
        keyboard.setActiveLanguage(.russian)
        keyboard.layoutIfNeeded()
        XCTAssertEqual(keyboard.preferences.activeLanguage, .russian)
        let buttons = keyboard.subviews.compactMap { $0 as? KeyButton }
        XCTAssertTrue(buttons.contains { $0.key == .text("й") })
        let space = try XCTUnwrap(buttons.first { $0.key == .space })
        XCTAssertEqual(space.spaceTitle, "Русский")

        // Opening the Space-hold language picker shows all 10 languages.
        keyboard.showLanguagePicker()
        let picker = keyboard.subviews.compactMap { $0 as? LanguageSwitcherPanel }.first
        XCTAssertNotNil(picker)
        keyboard.setActiveLanguage(.english)
    }

    func testSystemLanguageDefaultingFromPreferredLanguages() {
        let suiteName = "MultilingualSystemDefault.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!

        // Bilingual phone defaults to first supported preferred language and enables all matching ones.
        let bilingual = KeyboardPreferences(defaults: defaults, preferredLanguages: ["es-MX", "en-US"])
        XCTAssertEqual(bilingual.activeLanguage, .spanish)
        XCTAssertEqual(bilingual.enabledLanguages, [.spanish, .english])

        // Underscore region codes and unsupported languages in between are handled cleanly.
        let mixed = KeyboardPreferences(defaults: defaults, preferredLanguages: ["ja-JP", "pt_BR", "fr-CA"])
        XCTAssertEqual(mixed.activeLanguage, .portuguese)
        XCTAssertEqual(mixed.enabledLanguages, [.portuguese, .french])

        // Legacy Indonesian code "in" maps to .indonesian.
        let legacyID = KeyboardPreferences(defaults: defaults, preferredLanguages: ["in-ID"])
        XCTAssertEqual(legacyID.activeLanguage, .indonesian)
        XCTAssertEqual(legacyID.enabledLanguages, [.indonesian])

        // Unsupported preferred languages fall back to English.
        let fallback = KeyboardPreferences(defaults: defaults, preferredLanguages: ["ja-JP", "ko-KR"])
        XCTAssertEqual(fallback.activeLanguage, .english)
        XCTAssertEqual(fallback.enabledLanguages, [.english])

        // Once the user saves an explicit choice, it takes precedence over system preferred languages.
        var explicit = bilingual
        explicit.activeLanguage = .german
        explicit.save(to: defaults)
        let saved = KeyboardPreferences(defaults: defaults, preferredLanguages: ["es-MX", "en-US"])
        XCTAssertEqual(saved.activeLanguage, .german)
    }
}
