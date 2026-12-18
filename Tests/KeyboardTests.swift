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
                let gap = spaces[1].frame.minX - spaces[0].frame.maxX
                XCTAssertGreaterThanOrEqual(gap, width >= 760 ? 220 : 100)
                for item in placements {
                    XCTAssertFalse(board.suggestionFrame.intersects(item.frame))
                    XCTAssertFalse(board.dismissFrame.intersects(item.frame))
                }
                XCTAssertFalse(board.dismissFrame.intersects(board.suggestionFrame))
                XCTAssertFalse(board.dismissFrame.intersects(board.settingsFrame))
                XCTAssertGreaterThanOrEqual(board.dismissFrame.width, 40)
            }
        }
    }

    func testSplitRowsAlignAndStayNearOuterEdges() {
        for width in [669.0, 801, 951] {
            for page in [Layer.letters, .symbols, .more] {
                for globe in [false, true] {
                    let board = KeyboardLayout(size: CGSize(width: width, height: 255), layer: page, showsGlobe: globe)
                    let placements = board.placements().filter { $0.frame.minY >= 20 }
                    let leftHalf = placements.filter { $0.frame.midX < width / 2 }
                    let rightHalf = placements.filter { $0.frame.midX > width / 2 }
                    let leftRows = Dictionary(grouping: leftHalf) { Int($0.frame.minY.rounded()) }
                        .sorted { $0.key < $1.key }.map(\.value)
                    let rightRows = Dictionary(grouping: rightHalf) { Int($0.frame.minY.rounded()) }
                        .sorted { $0.key < $1.key }.map(\.value)
                    // Top row and bottom row share the same 5-column inner edges (under T and Y).
                    XCTAssertEqual(leftRows.first!.map(\.frame.maxX).max()!,
                                   leftRows.last!.map(\.frame.maxX).max()!, accuracy: 0.01)
                    XCTAssertEqual(rightRows.first!.map(\.frame.minX).min()!,
                                   rightRows.last!.map(\.frame.minX).min()!, accuracy: 0.01)
                    // Last two rows align flush with the outer edges.
                    for row in leftRows.suffix(2) {
                        XCTAssertEqual(row.map(\.frame.minX).min()!, 5, accuracy: 0.01)
                    }
                    for row in rightRows.suffix(2) {
                        XCTAssertEqual(row.map(\.frame.maxX).max()!, width - 5, accuracy: 0.01)
                    }
                    // On open Duo (801pt), top/bottom gap matches stock (~221pt hit / ~231pt cap)
                    // and staggered home/ZXCV rows keep a generous >160pt gap.
                    if width == 801 {
                        let outerGap = rightRows.last!.map(\.frame.minX).min()! - leftRows.last!.map(\.frame.maxX).max()!
                        XCTAssertEqual(outerGap, 221, accuracy: 1)
                        let innerGap = rightRows.map { $0.map(\.frame.minX).min()! }.min()!
                            - leftRows.map { $0.map(\.frame.maxX).max()! }.max()!
                        XCTAssertGreaterThan(innerGap, 160)
                    }
                }
            }
        }
    }

    func testPeriodPunctuationPicker() throws {
        let picker = try XCTUnwrap(Key.text(".").alternatePicker)
        let flat = picker.flatMap { $0 }
        for symbol in ["?", "!", ",", "'", "\"", "-", ":", ";", "(", ")", "/", "…"] {
            XCTAssertTrue(flat.contains(symbol), "Missing \(symbol) in period picker")
        }
        XCTAssertEqual(Key.text(".").alternate, "…")
        XCTAssertNil(Key.text(",").alternatePicker)
    }

    @MainActor
    func testSpaceBarForgivingHitTesting() {
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 801, height: 255))
        keyboard.showsGlobe = true
        keyboard.layoutIfNeeded()
        let buttons = keyboard.subviews.compactMap { $0 as? KeyButton }
        let spaces = buttons.filter { $0.key == .space }.sorted { $0.frame.minX < $1.frame.minX }
        XCTAssertEqual(spaces.count, 2)
        // Tap in the center gap on the bottom row hits the nearest Space key.
        let nearLeftGap = CGPoint(x: spaces[0].frame.maxX + 24, y: spaces[0].frame.midY)
        XCTAssertTrue(keyboard.hitTest(nearLeftGap, with: nil) === spaces[0])
        let nearRightGap = CGPoint(x: spaces[1].frame.minX - 24, y: spaces[1].frame.midY)
        XCTAssertTrue(keyboard.hitTest(nearRightGap, with: nil) === spaces[1])
        // Tap in the bottom padding below Space still hits Space.
        let belowSpace = CGPoint(x: spaces[1].frame.midX, y: keyboard.bounds.maxY - 1)
        XCTAssertTrue(keyboard.hitTest(belowSpace, with: nil) === spaces[1])
        // Tap in the center gap on the top rows does NOT hit Space.
        let upperGap = CGPoint(x: keyboard.bounds.midX, y: 80)
        XCTAssertFalse((keyboard.hitTest(upperGap, with: nil) as? KeyButton)?.key == .space)
        // Outer dead zones beside A and L forward to those edge letters.
        let aButton = buttons.first { $0.key == .text("a") }!
        let lButton = buttons.first { $0.key == .text("l") }!
        XCTAssertTrue(keyboard.hitTest(CGPoint(x: aButton.frame.minX - 10, y: aButton.frame.midY), with: nil) === aButton)
        XCTAssertTrue(keyboard.hitTest(CGPoint(x: lButton.frame.maxX + 10, y: lButton.frame.midY), with: nil) === lButton)
        // Outer margin beside Shift/Delete forwards to Shift/Delete, never jumping over them to Z or M.
        let shiftButton = buttons.first { $0.key == .shift }!
        let deleteButton = buttons.first { $0.key == .backspace }!
        XCTAssertTrue(keyboard.hitTest(CGPoint(x: shiftButton.frame.minX - 3, y: shiftButton.frame.midY), with: nil) === shiftButton)
        XCTAssertTrue(keyboard.hitTest(CGPoint(x: deleteButton.frame.maxX + 3, y: deleteButton.frame.midY), with: nil) === deleteButton)
        // Center split gap on the home row still returns the keyboard view, not a letter.
        XCTAssertTrue(keyboard.hitTest(CGPoint(x: keyboard.bounds.midX, y: aButton.frame.midY), with: nil) === keyboard)
    }

    @MainActor
    func testTwoFingerPinchSplitsAndJoinsWideKeyboard() {
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 801, height: 255))
        keyboard.layoutIfNeeded()
        let initialSplit = keyboard.preferences.split
        defer {
            // Restore initial split preference.
            if keyboard.preferences.split != initialSplit {
                _ = keyboard.applyPinch(scale: initialSplit ? 1.4 : 0.6, distanceDelta: initialSplit ? 60 : -60)
            }
        }
        if !keyboard.preferences.split {
            XCTAssertTrue(keyboard.applyPinch(scale: 1.4, distanceDelta: 60))
        }
        XCTAssertTrue(keyboard.preferences.split)
        // Small accidental drift does not toggle.
        XCTAssertFalse(keyboard.applyPinch(scale: 0.9, distanceDelta: -15))
        XCTAssertTrue(keyboard.preferences.split)
        // Deliberate pinch-in joins.
        XCTAssertTrue(keyboard.applyPinch(scale: 0.7, distanceDelta: -60))
        XCTAssertFalse(keyboard.preferences.split)
        // Deliberate spread-out splits again.
        XCTAssertTrue(keyboard.applyPinch(scale: 1.4, distanceDelta: 60))
        XCTAssertTrue(keyboard.preferences.split)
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
                    let board = KeyboardLayout(size: size, layer: .letters, showsGlobe: globe, tools: tools)
                    let placements = board.placements()
                    XCTAssertTrue(CGRect(origin: .zero, size: size).contains(board.dismissFrame.insetBy(dx: 0.1, dy: 0.1)))
                    XCTAssertFalse(board.dismissFrame.intersects(board.suggestionFrame))
                    XCTAssertFalse(board.dismissFrame.intersects(board.settingsFrame))
                    for key in [Key.voice, .paste] {
                        let matches = placements.filter { $0.key == key }
                        XCTAssertEqual(matches.count, 1)
                        let frame = matches[0].frame
                        XCTAssertTrue(CGRect(origin: .zero, size: size).contains(frame.insetBy(dx: 0.1, dy: 0.1)))
                        XCTAssertFalse(frame.insetBy(dx: 0.1, dy: 0.1).intersects(board.dismissFrame))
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
        // Accidental number-row hits inside words (like d9nt -> don't).
        XCTAssertEqual(fix("d9nt"), "don't")
        XCTAssertEqual(fix("D9nt"), "Don't")
        XCTAssertEqual(fix("y9u"), "you")
        XCTAssertEqual(fix("th3"), "the")
        XCTAssertEqual(fix("w8th"), "with")
        XCTAssertEqual(fix("h3llo"), "hello")
        XCTAssertEqual(fix("st0p"), "stop")
        // Keep real numbers, ordinals and identifiers literal.
        XCTAssertNil(fix("1st"))
        XCTAssertNil(fix("2nd"))
        XCTAssertNil(fix("3rd"))
        XCTAssertNil(fix("mp3"))
        XCTAssertNil(fix("v2"))
        XCTAssertNil(fix("iOS27"))
        XCTAssertNil(fix("2026"))
        XCTAssertNil(fix("utf8"))
    }

    @MainActor
    func testFrequencyRankedSuggestionsAndKeyboardProximityCorrection() throws {
        let engine = Completions()
        func fix(_ text: String) -> String? {
            WordContext(before: text, after: "", selected: false, shift: .off).flatMap(engine.correction)
        }
        func suggest(_ text: String) throws -> [String] {
            let context = try XCTUnwrap(WordContext(before: text, after: "", selected: false, shift: .off))
            return engine.suggestions(for: context)
        }
        // Adjacent-key typos prefer common English words over obscure or distant guesses.
        XCTAssertEqual(fix("ita"), "its")
        XCTAssertEqual(fix("Ita"), "Its")
        XCTAssertEqual(fix("thr"), "the")
        XCTAssertEqual(fix("yiu"), "you")
        XCTAssertEqual(fix("tge"), "the")
        XCTAssertEqual(fix("abd"), "and")
        XCTAssertEqual(fix("wuth"), "with")
        XCTAssertEqual(fix("thst"), "that")
        XCTAssertEqual(fix("hsve"), "have")
        XCTAssertEqual(fix("wnat"), "want")
        XCTAssertEqual(fix("wich"), "which")
        XCTAssertEqual(fix("i"), "I")
        // Missing-apostrophe contractions recover cleanly instead of mapping to unrelated words.
        XCTAssertEqual(fix("youd"), "you'd")
        XCTAssertEqual(fix("shes"), "she's")
        XCTAssertEqual(fix("hes"), "he's")
        XCTAssertEqual(fix("youve"), "you've")
        XCTAssertEqual(fix("theres"), "there's")
        XCTAssertEqual(fix("alot"), "a lot")
        // Short developer terms and ambiguous 3-letter typos are left alone.
        XCTAssertNil(fix("git"))
        XCTAssertNil(fix("vim"))
        XCTAssertNil(fix("cpu"))
        XCTAssertNil(fix("hwo"))
        XCTAssertNil(fix("onw"))
        // Suggestions use frequency order instead of alphabetical UITextChecker order,
        // and surface Space's pending autocorrection in the strip.
        XCTAssertEqual(try suggest("it"), ["it", "it's", "its"])
        XCTAssertEqual(try suggest("ita").prefix(2), ["ita", "its"])
        XCTAssertTrue((try suggest("thr")).contains("the"))
        let stSuggestions = try suggest("st")
        XCTAssertTrue(stSuggestions.contains("still"), "Unexpected 'st' suggestions: \(stSuggestions)")
        let proSuggestions = try suggest("pro")
        XCTAssertTrue(proSuggestions.contains("problem") || proSuggestions.contains("probably"),
                      "Unexpected 'pro' suggestions: \(proSuggestions)")
        let fuSuggestions = try suggest("fu")
        XCTAssertFalse(fuSuggestions.contains("fuck"), "Profanity leaked into 'fu' suggestions: \(fuSuggestions)")
        let ipSuggestions = try suggest("ip")
        XCTAssertTrue(ipSuggestions.contains("iPhone"), "Expected canonical casing in 'ip' suggestions: \(ipSuggestions)")
        // Broken contraction stems and inflated fragments are excluded from completions.
        XCTAssertFalse((try suggest("did")).contains("didn"))
        XCTAssertFalse((try suggest("could")).contains("couldn"))
        XCTAssertFalse((try suggest("do")).contains("don"))
        XCTAssertFalse((try suggest("must")).contains("mustn"))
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

    func testSwipeOverNumberRow() {
        for width in [466.0, 801, 951] {
            let size = CGSize(width: width, height: KeyboardLayout.preferredHeight(width: width, compactHeight: false))
            let layout = KeyboardLayout(size: size, layer: .letters, showsGlobe: true, numberRow: true)
            let placements = layout.placements()
            let letterKeys = placements.compactMap { placement -> (String, CGRect)? in
                guard placement.key.isLetter, case .text(let label) = placement.key else { return nil }
                return (label, placement.frame)
            }
            let numberRowY = placements.first { $0.key == .text("5") }!.frame.midY
            let decoder = SwipeDecoder(keys: letterKeys)

            // Arc up over the number row while swiping "we", "you", "report", "write".
            for word in ["we", "you", "write", "report", "people"] {
                var path = gesture(word, keys: letterKeys)
                for i in path.indices where i % 2 == 1 {
                    if path[i].y < numberRowY + 45 { path[i].y = numberRowY }
                }
                // Also overshoot the final lift onto the number row when the last letter is on QWERTY.
                if let lastChar = word.last, "qwertyuiop".contains(lastChar), !path.isEmpty {
                    path[path.count - 1].y = numberRowY
                }
                XCTAssertEqual(decoder.candidates(for: path).first, word, "\(word) over numbers at \(width)")
            }
        }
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

    func testSwipeTuningPrefersCommonWordsAndForgivesImprecisePaths() {
        for width in [390.0, 801.0] {
            let keys = geometry(width)
            let decoder = SwipeDecoder(keys: keys)
            let pitch = keys[0].1.width
            let rowHeight = keys[0].1.height
            func center(_ letter: String) -> CGPoint {
                let frame = keys.first { $0.0 == letter }!.1
                return CGPoint(x: frame.midX, y: frame.midY)
            }

            // Drifting left from 's' toward 'a' when swiping "its" should never pick "ita".
            let i = center("i"), t = center("t"), s = center("s"), a = center("a")
            for drift in [0.0, 0.3, 0.5, 0.7] {
                let end = CGPoint(x: s.x + (a.x - s.x) * drift, y: s.y)
                let candidates = decoder.candidates(for: [i, t, end])
                XCTAssertTrue(candidates.first == "it's" || candidates.first == "its",
                              "Expected it's/its at drift \(drift) on \(width), got \(candidates)")
                XCTAssertFalse(candidates.contains("ita"), "Unexpected 'ita' at drift \(drift) on \(width)")
            }

            // Cutting 'o' short toward 'i' when swiping "you" should pick "you", not "yiu".
            let y = center("y"), o = center("o"), u = center("u")
            let cutO = CGPoint(x: o.x - 0.65 * pitch, y: o.y)
            XCTAssertEqual(decoder.candidates(for: [y, cutO, u]).first, "you", "cut 'you' on \(width)")

            // Drifting slightly toward 'r' when ending "the" should pick "the", not "thr".
            let h = center("h"), e = center("e"), r = center("r")
            let driftE = CGPoint(x: e.x + (r.x - e.x) * 0.45, y: e.y)
            XCTAssertEqual(decoder.candidates(for: [t, h, driftE]).first, "the", "drift 'the' on \(width)")

            // Short adjacent-key swipes should register instead of returning empty.
            let w = center("w")
            let shortWe = [CGPoint(x: w.x + 0.25 * pitch, y: w.y), CGPoint(x: e.x - 0.25 * pitch, y: e.y)]
            XCTAssertEqual(decoder.candidates(for: shortWe).first, "we", "short 'we' on \(width)")

            // Same-key back-and-forth jitter must not decode as a word.
            let jitterW = [w, CGPoint(x: w.x + 14, y: w.y), w]
            XCTAssertTrue(decoder.candidates(for: jitterW).isEmpty, "jitter on W should stay empty on \(width)")

            // Exact center-to-center paths should not be overpowered by slightly more frequent neighbors.
            func exactPath(_ word: String) -> [CGPoint] {
                var pts = [CGPoint]()
                var previousChar: Character?
                for ch in word where ch != previousChar {
                    previousChar = ch
                    let choices = keys.filter { $0.0 == String(ch) }
                    let frame = pts.last.map { prev in
                        choices.min { hypot($0.1.midX - prev.x, $0.1.midY - prev.y) < hypot($1.1.midX - prev.x, $1.1.midY - prev.y) }!.1
                    } ?? choices[0].1
                    let next = CGPoint(x: frame.midX, y: frame.midY)
                    if let prev = pts.last {
                        for frac in [0.25, 0.5, 0.75] {
                            pts.append(CGPoint(x: prev.x + (next.x - prev.x) * frac, y: prev.y + (next.y - prev.y) * frac))
                        }
                    }
                    pts.append(next)
                }
                return pts
            }
            for word in ["code", "horse", "daddy", "story", "ended", "happily", "planted", "bank", "there"] {
                XCTAssertEqual(decoder.candidates(for: exactPath(word)).first, word, "exact '\(word)' on \(width)")
            }

            // Short lift-off hooks at the end of a word should keep the intended word first.
            var helloHook = gesture("hello", keys: keys)
            helloHook.append(CGPoint(x: helloHook.last!.x + 0.55 * pitch, y: helloHook.last!.y))
            XCTAssertEqual(decoder.candidates(for: helloHook).first, "hello", "hello+hook on \(width)")

            var swipeHook = gesture("swipe", keys: keys)
            swipeHook.append(CGPoint(x: swipeHook.last!.x + 0.60 * pitch, y: swipeHook.last!.y))
            XCTAssertEqual(decoder.candidates(for: swipeHook).first, "swipe", "swipe+hook on \(width)")

            // Mild downward lift-off overshoot below the bottom row still decodes.
            let c = center("c"), n = center("n")
            let overshootCan = [c, a, CGPoint(x: n.x, y: n.y + 0.75 * rowHeight)]
            XCTAssertEqual(decoder.candidates(for: overshootCan).first, "can", "overshoot 'can' on \(width)")

            // Rounding corners on multi-letter words (passing ~0.55 keys short of interior letters) still works.
            for word in ["hello", "world", "people", "keyboard", "something"] {
                var waypoints = [CGPoint]()
                var previousChar: Character?
                for ch in word where ch != previousChar {
                    previousChar = ch
                    let choices = keys.filter { $0.0 == String(ch) }
                    let frame = waypoints.last.map { prev in
                        choices.min { hypot($0.1.midX - prev.x, $0.1.midY - prev.y) < hypot($1.1.midX - prev.x, $1.1.midY - prev.y) }!.1
                    } ?? choices[0].1
                    waypoints.append(CGPoint(x: frame.midX, y: frame.midY))
                }
                var rounded = waypoints
                for idx in 1..<(waypoints.count - 1) {
                    let mid = CGPoint(x: (waypoints[idx - 1].x + waypoints[idx + 1].x) / 2,
                                      y: (waypoints[idx - 1].y + waypoints[idx + 1].y) / 2)
                    let dx = mid.x - waypoints[idx].x, dy = mid.y - waypoints[idx].y
                    let dist = max(1, hypot(dx, dy))
                    let cut = min(dist * 0.3, 0.55 * pitch)
                    rounded[idx] = CGPoint(x: waypoints[idx].x + dx * cut / dist,
                                           y: waypoints[idx].y + dy * cut / dist)
                }
                let candidates = decoder.candidates(for: rounded)
                XCTAssertEqual(candidates.first, word, "rounded '\(word)' on \(width), got \(candidates)")
            }
        }
    }

    @MainActor
    func testKeyboardViewSwipeRegistrationWithOvershootAndNumberStart() throws {
        final class MockHost: KeyboardHost {
            var text = ""
            var beforeCursor: String? { text }
            var afterCursor: String? { "" }
            var hasSelection: Bool { false }
            var capitalization: UITextAutocapitalizationType { .none }
            var smartPeriod: Bool { false }
            var allowsCorrection: Bool { true }
            var returnType: UIReturnKeyType { .default }
            var isPreview: Bool { true }
            var hasFullAccess: Bool { true }
            func applyKeyboardSize(_ preferences: KeyboardPreferences) {}
            func startDictation() {}
            func dismissKeyboard() {}
            func apply(_ edit: TypingState.Edit) {
                switch edit {
                case .insert(let s): text += s
                case .delete: if !text.isEmpty { text.removeLast() }
                case .replaceSpaceWithPeriod:
                    if text.hasSuffix(" ") { text.removeLast() }
                    text += ". "
                }
            }
            func moveCursor(by offset: Int) {}
            func configureGlobe(_ button: UIControl) {}
        }

        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 801, height: 255))
        let host = MockHost()
        keyboard.host = host
        keyboard.layoutIfNeeded()
        let buttons = keyboard.subviews.compactMap { $0 as? KeyButton }
        func frame(_ value: String) -> CGRect? {
            buttons.first { $0.key == .text(value) }?.frame
        }

        // Lift-off overshooting below 'n' onto Space still registers "can".
        let c = try XCTUnwrap(frame("c")), a = try XCTUnwrap(frame("a")), n = try XCTUnwrap(frame("n"))
        XCTAssertTrue(keyboard.commitSwipe([
            CGPoint(x: c.midX, y: c.midY),
            CGPoint(x: a.midX, y: a.midY),
            CGPoint(x: n.midX, y: n.maxY + 18)
        ]))
        XCTAssertEqual(host.text, "can")

        // Lift-off overshooting past 't' into the Duo split gap still registers "it".
        host.text = ""
        let i = try XCTUnwrap(frame("i")), t = try XCTUnwrap(frame("t"))
        XCTAssertTrue(keyboard.commitSwipe([
            CGPoint(x: i.midX, y: i.midY),
            CGPoint(x: t.maxX + 18, y: t.midY)
        ]))
        XCTAssertEqual(host.text, "it")

        // Number-row checks only apply when the number row is enabled in preferences.
        if let two = frame("2"), let three = frame("3"), let five = frame("5"),
           let h = frame("h"), let e = frame("e") {
            // Starting slightly high on '5' and swiping through 'h' -> 'e' registers "the".
            host.text = ""
            XCTAssertTrue(keyboard.commitSwipe([
                CGPoint(x: five.midX, y: five.midY),
                CGPoint(x: h.midX, y: h.midY),
                CGPoint(x: e.midX, y: e.midY)
            ]))
            XCTAssertEqual(host.text, "the")

            // Horizontal drag from '2' to '3' just 1pt above the letter row must NOT trigger "we".
            host.text = ""
            let q = try XCTUnwrap(frame("q"))
            XCTAssertFalse(keyboard.commitSwipe([
                CGPoint(x: two.midX, y: q.minY - 1),
                CGPoint(x: three.midX, y: q.minY - 1)
            ]))
            XCTAssertEqual(host.text, "")
        }

        // Short near-key drift on a letter falls back to inserting the key instead of dropping input.
        host.text = ""
        let wButton = try XCTUnwrap(buttons.first { $0.key == .text("w") })
        let wFrame = wButton.frame
        wButton.onStroke?(.ended(points: [
            CGPoint(x: wFrame.midX, y: wFrame.midY),
            CGPoint(x: wFrame.midX + 14, y: wFrame.midY)
        ], originKey: .text("w"), originFrame: wFrame))
        XCTAssertEqual(host.text, "w")

        // Dragging up into the toolbar/suggestion strip cancels cleanly.
        host.text = ""
        let h = try XCTUnwrap(frame("h"))
        XCTAssertFalse(keyboard.commitSwipe([
            CGPoint(x: t.midX, y: t.midY),
            CGPoint(x: h.midX, y: 12)
        ]))
        XCTAssertEqual(host.text, "")

        // Switching to the symbols layer must NOT attach stroke tracking to digit keys.
        let symbolsButton = try XCTUnwrap(buttons.first { $0.key == .symbols })
        symbolsButton.onPress?(.symbols)
        keyboard.layoutIfNeeded()
        let symbolButtons = keyboard.subviews.compactMap { $0 as? KeyButton }
        for digit in symbolButtons where digit.key.isNumber {
            XCTAssertNil(digit.onStroke, "Symbols-layer digit \(digit.key) should not track swipes")
        }
    }
}
