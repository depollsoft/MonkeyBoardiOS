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
                let height = KeyboardLayout.preferredHeight(width: width, compactHeight: false, tools: tools)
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

    func testSkipSelectionsAddressesAndMidword() {
        XCTAssertNil(WordContext(before: "Hel", after: "lo", selected: false, shift: .off))
        XCTAssertNil(WordContext(before: "Hel", after: "", selected: true, shift: .off))
        XCTAssertNil(WordContext(before: "person@dep", after: "", selected: false, shift: .off))
        XCTAssertNil(WordContext(before: "some_code", after: "", selected: false, shift: .off))
    }
}
