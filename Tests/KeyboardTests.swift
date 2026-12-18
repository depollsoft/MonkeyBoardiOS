import XCTest
import UIKit

final class KeyboardTests: XCTestCase {
    func testPixelMappingInBothLayouts() {
        let expected = zip("qwertyuiopasdfghjklzxcvbnm", "%\\|=[]<>{}@#$_&-+()*\"':;!?")
        for width in [466.0, 951.0] {
            let layout = KeyboardLayout(size: CGSize(width: width, height: 278), layer: .letters, showsGlobe: true)
            let keys = layout.placements().map(\.key)
            for (letter, symbol) in expected {
                let key = Key.text(String(letter))
                XCTAssertEqual(keys.filter { $0 == key }.count, layout.split && "gv".contains(letter) ? 2 : 1)
                XCTAssertEqual(key.alternate, String(symbol))
            }
            for character in "1234567890,." { XCTAssertTrue(keys.contains(.text(String(character)))) }
            XCTAssertEqual(keys.filter { $0 == .space }.count, layout.split ? 2 : 1)
        }
    }

    func testWideKeyboardUsesTheSystemWidthOnce() {
        for width in [640.0, 669, 801, 951, 1024] {
            for page in [Layer.letters, .symbols, .more] {
                let size = CGSize(width: width, height: 322)
                let board = KeyboardLayout(size: size, layer: page, showsGlobe: true)
                let placements = board.placements()
                let textKeys = placements.filter { if case .text = $0.key { return true }; return false }
                XCTAssertEqual(textKeys.map { $0.frame.minX }.min()!, 5, accuracy: 0.01)
                XCTAssertEqual(textKeys.map { $0.frame.maxX }.max()!, width - 5, accuracy: 0.01)
                let spaces = placements.filter { $0.key == .space }
                XCTAssertEqual(spaces[1].frame.minX - spaces[0].frame.maxX, 52, accuracy: 0.01)
                for item in placements { XCTAssertFalse(board.suggestionFrame.intersects(item.frame)) }
            }
        }
    }

    func testShorterHeightAndOptionalNumberRow() {
        for compact in [false, true] {
            for width in [320.0, 390, 669, 801, 951] {
                var previous: CGFloat = 0
                for setting in KeyboardPreferences.Height.allCases {
                    let height = KeyboardLayout.preferredHeight(width: width, compactHeight: compact, height: setting)
                    XCTAssertGreaterThan(height, previous)
                    previous = height
                    let reduced = KeyboardLayout.preferredHeight(width: width, compactHeight: compact,
                                                                height: setting, numberRow: false)
                    XCTAssertLessThan(reduced, height)
                    for layer in [Layer.letters, .symbols, .more] {
                        let layout = KeyboardLayout(size: CGSize(width: width, height: reduced), layer: layer,
                                                    showsGlobe: true, numberRow: false)
                        for item in layout.placements() {
                            XCTAssertGreaterThanOrEqual(item.frame.minY, 0)
                            XCTAssertLessThanOrEqual(item.frame.maxY, reduced)
                            XCTAssertFalse(item.frame.intersects(layout.suggestionFrame))
                        }
                    }
                }
            }
        }
        XCTAssertEqual(KeyboardLayout.preferredHeight(width: 801, compactHeight: false), 255)
    }

    func testSettingsDefaultsAndPersistence() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var preferences = KeyboardPreferences(defaults: defaults)
        XCTAssertTrue(preferences.autoCorrect)
        XCTAssertTrue(preferences.numbers)
        XCTAssertEqual(preferences.haptics, .light)
        XCTAssertEqual(preferences.hold.milliseconds, 300)
        preferences.autoCorrect = false
        preferences.haptics = .off
        preferences.hold = .slow
        preferences.numbers = false
        preferences.split = false
        preferences.save(to: defaults)
        XCTAssertEqual(preferences, KeyboardPreferences(defaults: defaults))
        XCTAssertNil(preferences.haptics.impact)
        let size = CGSize(width: 801, height: 322)
        let keys = KeyboardLayout(size: size, layer: .letters, showsGlobe: true,
                                  splitEnabled: preferences.split, numberRow: preferences.numbers).placements()
        XCTAssertEqual(keys.filter { $0.key == .space }.count, 1)
        XCTAssertFalse(keys.contains { $0.key == .text("1") })
    }

    func testGboardSymbolRows() {
        XCTAssertEqual(Layer.symbols.rows, ["1234567890", "@#$_&-+()/", "*\"':;!?"])
        XCTAssertEqual(Layer.more.rows, ["~`|•√π÷×¶∆", "£¢€¥^°={}\\", "%©®™✓[]"])
        for width in [390.0, 801] {
            for page in [Layer.symbols, .more] {
                let items = KeyboardLayout(size: CGSize(width: width, height: 322), layer: page, showsGlobe: true).placements()
                XCTAssertFalse(items.contains { $0.key.isLetter })
                XCTAssertTrue(items.contains { $0.key == .text(page == .more ? "<" : ",") })
                XCTAssertTrue(items.contains { $0.key == .text(page == .more ? ">" : ".") })
                XCTAssertTrue(items.contains { $0.key == .more })
            }
        }
    }

    func testHitRegionsFitAndStayOffFold() {
        for width in [320.0, 390, 466, 639, 640, 669, 678, 867, 951, 1024] {
            let size = CGSize(width: width, height: 266)
            for layer in [Layer.letters, .symbols, .more] {
                for globe in [true, false] {
                    let placements = KeyboardLayout(size: size, layer: layer, showsGlobe: globe).placements()
                    XCTAssertEqual(placements.contains { $0.key == .globe }, globe)
                    for (i, placement) in placements.enumerated() {
                        let hit = placement.frame.insetBy(dx: 0.01, dy: 0.01)
                        XCTAssertTrue(CGRect(origin: .zero, size: size).contains(hit))
                        XCTAssertGreaterThan(hit.width, 31)
                        if width >= 640 {
                            XCTAssertTrue(hit.maxX <= width / 2 - 20 || hit.minX >= width / 2 + 20)
                        }
                        for other in placements.dropFirst(i + 1) {
                            XCTAssertFalse(hit.intersects(other.frame), "\(placement) overlaps \(other) at \(width)")
                        }
                    }
                }
            }
        }
    }

    func testToolPlacements() {
        for tools in ToolPlacement.allCases {
            for width in [320.0, 390, 466, 640, 678, 867, 903, 951, 1194] {
                let height = KeyboardLayout.preferredHeight(width: width, compactHeight: false)
                let size = CGSize(width: width, height: height)
                for globe in [false, true] {
                    let placements = KeyboardLayout(size: size, layer: .letters, showsGlobe: globe, tools: tools).placements()
                    for key in [Key.voice, .paste] {
                        let matches = placements.filter { $0.key == key }
                        XCTAssertEqual(matches.count, 1)
                        let frame = matches[0].frame
                        XCTAssertTrue(CGRect(origin: .zero, size: size).contains(frame.insetBy(dx: 0.1, dy: 0.1)))
                        XCTAssertEqual(frame.minY < 10, tools == .toolbar)
                        for other in placements where other.key != key {
                            XCTAssertFalse(frame.insetBy(dx: 0.1, dy: 0.1).intersects(other.frame))
                        }
                    }
                }
            }
        }
    }

    func testSymbolsCanAlsoBeTapped() {
        let keys = [Layer.symbols, .more].flatMap { layer in
            KeyboardLayout(size: CGSize(width: 390, height: 266), layer: layer, showsGlobe: false)
                .placements().map(\.key)
        }
        for letter in "qwertyuiopasdfghjklzxcvbnm" {
            let value = Key.text(String(letter)).alternate!
            XCTAssertTrue(keys.contains(.text(value)))
        }
    }

    func testShiftDoesNotTransformAlternateOrSwitchLayers() {
        var state = TypingState()
        state.updateCapitalization(before: "", style: .sentences)
        XCTAssertEqual(state.press(.text("m"), before: "", smartPeriod: true, at: 0), .insert("M"))
        XCTAssertEqual(state.press(.text("m"), before: "M", smartPeriod: true, at: 1), .insert("m"))
        for time in [2.0, 2.2] { _ = state.press(.shift, before: "Mm", smartPeriod: true, at: time) }
        XCTAssertEqual(state.shift, .locked)
        XCTAssertEqual(state.press(.text("?"), before: "Mm", smartPeriod: true, at: 3), .insert("?"))
        XCTAssertEqual(state.layer, .letters)
        XCTAssertEqual(state.shift, .locked)
        XCTAssertEqual(state.press(.text("n"), before: "Mm?", smartPeriod: true, at: 4), .insert("N"))
    }

    func testContextAndDoubleSpace() {
        var state = TypingState()
        for sample in ["", "Go! ", "Test?” ", "hello\n"] {
            state.updateCapitalization(before: sample, style: .sentences)
            XCTAssertEqual(state.shift, .once)
        }
        state.updateCapitalization(before: "Go!", style: .sentences)
        XCTAssertEqual(state.shift, .off)
        state.updateCapitalization(before: "", style: .none)
        XCTAssertEqual(state.shift, .off)
        XCTAssertEqual(state.press(.space, before: "Hi", smartPeriod: true, at: 1), .insert(" "))
        XCTAssertEqual(state.press(.space, before: "Hi ", smartPeriod: true, at: 1.2), .replaceSpaceWithPeriod)
        _ = state.press(.space, before: "a", smartPeriod: false, at: 2)
        XCTAssertEqual(state.press(.space, before: "a ", smartPeriod: false, at: 2.2), .insert(" "))
        _ = state.press(.space, before: "b", smartPeriod: true, at: 3)
        state.movedCursor()
        XCTAssertEqual(state.press(.space, before: "c ", smartPeriod: true, at: 3.1), .insert(" "))
    }
}

final class CompletionTests: XCTestCase {
    @MainActor
    func testCompletionsAndCasing() throws {
        let engine = Completions()
        let first = try XCTUnwrap(WordContext(before: "", after: "", selected: false, shift: .once))
        XCTAssertEqual(engine.suggestions(for: first), ["I", "The", "I'm"])
        let context = try XCTUnwrap(WordContext(before: "Hel", after: "", selected: false, shift: .off))
        XCTAssertEqual(engine.suggestions(for: context), ["Hel", "Hello", "Help"])
        XCTAssertEqual(context.edit(for: "Hello").text, "lo ")
        XCTAssertEqual(context.edit(for: "Hello").deletions, 0)
        let correction = try XCTUnwrap(WordContext(before: "I dont", after: ".", selected: false, shift: .off))
        XCTAssertEqual(engine.suggestions(for: correction)[1], "don't")
        XCTAssertEqual(correction.edit(for: "don't").deletions, 4)
        XCTAssertEqual(correction.edit(for: "don't").text, "don't")
    }

    @MainActor
    func testConservativeCorrection() {
        let engine = Completions()
        func fix(_ text: String, after: String = "") -> String? {
            WordContext(before: text, after: after, selected: false, shift: .off).flatMap(engine.correction)
        }
        XCTAssertEqual(fix("Teh"), "The")
        XCTAssertNil(fix("TEH"))
        XCTAssertNil(fix("foo_teh"))
        XCTAssertEqual(fix("Teh", after: " more"), "The")
        XCTAssertNil(fix("Teh", after: "er"))
        XCTAssertEqual(fix("ctually"), "actually")
        XCTAssertEqual(fix("Doesnt"), "Doesn't")
        XCTAssertEqual(fix("match te"), "the")
        XCTAssertEqual(fix("couldnt"), "couldn't")
        XCTAssertNil(fix("its"))
        XCTAssertNil(fix("well"))
        XCTAssertNil(fix("ssh"))
        XCTAssertNil(fix("person@teh"))
        XCTAssertEqual(engine.accidentalPeriod(in: "its also.not")?.replacement, "also not")
        XCTAssertNil(engine.accidentalPeriod(in: "open example.com"))
        XCTAssertNil(engine.accidentalPeriod(in: "try https://also.not"))
        XCTAssertNil(engine.accidentalPeriod(in: "hey hello.world"))
        XCTAssertEqual(Completions.recoverSpelling("ctually", ranks: ["actually": 10]), "actually")
        XCTAssertNil(Completions.recoverSpelling("word", ranks: ["word": 1, "world": 2]))
        XCTAssertNil(fix("iPhone"))
        XCTAssertTrue(Completions.isSingleTypo("teh", "the"))
        XCTAssertTrue(Completions.isSingleTypo("helllo", "hello"))
        XCTAssertTrue(Completions.isSingleTypo("helo", "hello"))
        XCTAssertFalse(Completions.isSingleTypo("house", "haste"))
    }

    func testSkipSelectionsAddressesAndMidword() {
        XCTAssertNil(WordContext(before: "Hel", after: "lo", selected: false, shift: .off))
        XCTAssertNil(WordContext(before: "Hel", after: "", selected: true, shift: .off))
        XCTAssertNil(WordContext(before: "person@dep", after: "", selected: false, shift: .off))
        XCTAssertNil(WordContext(before: "some_code", after: "", selected: false, shift: .off))
    }
}

final class SwipeTests: XCTestCase {
    private func geometry(_ width: CGFloat) -> [(String, CGRect)] {
        let size = CGSize(width: width, height: KeyboardLayout.preferredHeight(width: width, compactHeight: false))
        let layout = KeyboardLayout(size: size, layer: .letters, showsGlobe: true)
        return layout.placements().compactMap {
            guard $0.key.isLetter, case .text(let label) = $0.key else { return nil }
            return (label, $0.frame)
        }
    }

    private func gesture(_ word: String, keys: [(String, CGRect)], right: Bool = false) -> [CGPoint] {
        var trace = [CGPoint]()
        for letter in word.lowercased() where letter != "'" {
            let choices = keys.filter { $0.0 == String(letter) }
            let frame = (right ? choices.last! : choices.first!).1
            let point = CGPoint(x: frame.midX + 4, y: frame.midY - 3)
            if let a = trace.last {
                for fraction in [0.25, 0.5, 0.75] {
                    trace.append(CGPoint(x: a.x + (point.x - a.x) * fraction - 5,
                                         y: a.y + (point.y - a.y) * fraction + 6))
                }
            }
            trace.append(point)
        }
        return trace
    }

    func testRecognitionAcrossDisplays() {
        XCTAssertGreaterThan(SwipeLexicon.shared.buckets.reduce(0) { $0 + $1.count }, 45_000)
        for width in [390.0, 466, 669, 951, 1194] {
            let keys = geometry(width)
            let decoder = SwipeDecoder(keys: keys)
            for word in ["hello", "world", "coffee", "swipe", "keyboard", "monkey", "don't"] {
                let path = gesture(word, keys: keys)
                XCTAssertEqual(decoder.candidates(for: path).first, word, "\(word) at \(width)")
            }
        }
    }

    func testEitherThumbAndAmbiguousPaths() {
        let keys = geometry(951)
        let decoder = SwipeDecoder(keys: keys)
        for right in [true, false] {
            for word in ["give", "going", "very", "good"] {
                let path = gesture(word, keys: keys, right: right)
                XCTAssertEqual(decoder.candidates(for: path).first, word)
            }
        }
        let matches = decoder.candidates(for: gesture("to", keys: keys))
        XCTAssertEqual(matches.first, "to")
        XCTAssertTrue(matches.contains("too"))
        XCTAssertTrue(decoder.candidates(for: [.zero]).isEmpty)
        XCTAssertTrue(decoder.candidates(for: [.zero, CGPoint(x: 900, y: 320)]).isEmpty)
        let center = gesture("a", keys: keys)[0]
        XCTAssertTrue(decoder.candidates(for: [center, center, center]).isEmpty)
    }

    func testSwipeAlternativesAreScopedToLastInsertion() throws {
        var result = try XCTUnwrap(SwipeInsertion(words: ["to", "too"], before: "Go", after: ".", shift: .off, selected: false))
        XCTAssertEqual(result.text, " to")
        XCTAssertTrue(result.matches(before: "Go to", after: ".", selected: false))
        XCTAssertFalse(result.matches(before: "Go to", after: "more", selected: false))
        XCTAssertFalse(result.matches(before: "Go to", after: ".", selected: true))
        XCTAssertFalse(result.matches(before: "Go t", after: "o.", selected: false))
        result.select(1)
        XCTAssertEqual(result.text, " too")
        XCTAssertEqual(SwipeInsertion(words: ["hello"], before: "", after: nil, shift: .once, selected: false)?.text, "Hello")
        XCTAssertEqual(SwipeInsertion(words: ["hi"], before: "I ", after: nil, shift: .locked, selected: false)?.text, "HI")
    }
}
