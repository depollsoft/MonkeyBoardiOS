import XCTest

@MainActor
final class KeyboardUITests: XCTestCase {
    func testTapsHoldsAndEditing() {
        let app = XCUIApplication()
        app.launch()
        let editor = app.textViews["sample"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))

        func key(_ id: String) -> XCUIElement {
            app.descendants(matching: .any)["key." + id].firstMatch
        }

        key("m").tap()
        key("n").press(forDuration: 0.55)
        key("m").press(forDuration: 0.55)
        key("c").press(forDuration: 0.55)
        key("v").press(forDuration: 0.55)
        XCTAssertEqual(editor.value as? String, "M!?':")
        key("delete").tap()
        key("1").tap()
        key(",").tap()
        key(".").tap()
        key("space").tap()
        key("a").tap()
        XCTAssertEqual(editor.value as? String, "M!?'1,. A")
        key("123").tap()
        key("#+=").tap()
        key("~").tap()
        key("abc").tap()
        key("b").tap()
        XCTAssertEqual(editor.value as? String, "M!?'1,. A~b")
        app.buttons["Copy"].tap()
        app.buttons["Clear"].tap()
        let paste = app.descendants(matching: .any)["pasteText"].firstMatch
        XCTAssertTrue(paste.waitForExistence(timeout: 4))
        paste.tap()
        XCTAssertTrue(app.buttons["Clear"].waitForExistence(timeout: 4))
        XCTAssertEqual(editor.value as? String, "M!?'1,. A~b")
        app.buttons["Clear"].tap()
        key("f").press(forDuration: 0.55)
        key("h").press(forDuration: 0.55)
        XCTAssertEqual(editor.value as? String, "_-")
        key("123").press(forDuration: 0.7)
        XCTAssertTrue(app.switches["Swipe typing"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.switches["Auto-Correction"].exists)
        app.buttons["Toolbar"].tap()
        key("m").tap()
        XCTAssertEqual(editor.value as? String, "_-m")
        key("123").press(forDuration: 0.7)
        app.buttons["Outer edges"].tap()
        key("123").press(forDuration: 0.7)
        app.buttons["Toolbar"].tap()
    }

    func testCompleteThenPunctuate() {
        let app = XCUIApplication()
        app.launch()
        let editor = app.textViews["sample"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        for key in ["h", "e", "l"] {
            app.descendants(matching: .any)["key." + key].firstMatch.tap()
        }
        let complete = app.buttons["completion.1"]
        XCTAssertTrue(complete.waitForExistence(timeout: 4))
        XCTAssertEqual(complete.label, "Insert Hello")
        complete.tap()
        XCTAssertEqual(editor.value as? String, "Hello ")
        app.descendants(matching: .any)["key.n"].firstMatch.press(forDuration: 0.55)
        XCTAssertEqual(editor.value as? String, "Hello!")
    }

    func testSystemKeyboardHandoff() {
        let app = XCUIApplication()
        app.launch()
        let controls = app.descendants(matching: .any)
        let mic = controls["key.dictate"].firstMatch
        XCTAssertTrue(mic.waitForExistence(timeout: 10))
        mic.tap()
        let back = app.buttons["Back to Monkey"]
        XCTAssertTrue(back.waitForExistence(timeout: 8))
        if app.buttons["Continue"].exists { app.buttons["Continue"].tap() }
        back.tap()
        XCTAssertTrue(mic.waitForExistence(timeout: 8))
        controls["key.m"].firstMatch.tap()
        XCTAssertEqual(app.textViews["sample"].value as? String, "M")
    }

    func testOptInCorrectionUndo() {
        let app = XCUIApplication()
        app.launchArguments = ["-autoCorrect", "YES"]
        app.launch()
        let editor = app.textViews["sample"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        func tap(_ key: String) { app.descendants(matching: .any)["key." + key].firstMatch.tap() }
        for key in ["t", "e", "h", "space"] { tap(key) }
        XCTAssertEqual(editor.value as? String, "The ")
        tap("delete")
        XCTAssertEqual(editor.value as? String, "Teh")
        tap("space")
        XCTAssertEqual(editor.value as? String, "Teh ")
    }

    func testSwipeAlternativesAndDelete() {
        let app = XCUIApplication()
        app.launch()
        let editor = app.textViews["sample"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        func key(_ name: String) -> XCUIElement {
            app.descendants(matching: .any)["key." + name].firstMatch
        }
        func swipe(_ from: String, _ to: String) {
            let center = CGVector(dx: 0.5, dy: 0.5)
            key(from).coordinate(withNormalizedOffset: center).press(
                forDuration: 0.05, thenDragTo: key(to).coordinate(withNormalizedOffset: center),
                withVelocity: .default, thenHoldForDuration: 0
            )
        }
        swipe("t", "o")
        XCTAssertEqual(editor.value as? String, "To")
        app.buttons["Replace with Too"].tap()
        XCTAssertEqual(editor.value as? String, "Too")
        swipe("h", "i")
        XCTAssertEqual(editor.value as? String, "Too hi")
        key("delete").tap()
        XCTAssertEqual(editor.value as? String, "Too")
        key("n").press(forDuration: 0.55)
        XCTAssertEqual(editor.value as? String, "Too!")
    }
}
