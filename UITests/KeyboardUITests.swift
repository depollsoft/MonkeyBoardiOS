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
        // Holding period opens the Gboard-style punctuation picker (default '?').
        key(".").press(forDuration: 0.55)
        XCTAssertEqual(editor.value as? String, "_-?")
        key("delete").tap()
        key("123").press(forDuration: 0.7)
        app.buttons["Typing"].tap()
        XCTAssertTrue(app.switches["Swipe typing"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.switches["Auto-Correction"].exists)
        app.buttons["Layout"].tap()
        app.buttons["Toolbar"].tap()
        app.buttons["Done"].tap()
        key("m").tap()
        XCTAssertEqual(editor.value as? String, "_-m")
        key("123").press(forDuration: 0.7)
        app.buttons["Outer edges"].tap()
        app.buttons["Done"].tap()
        key("123").press(forDuration: 0.7)
        app.buttons["Toolbar"].tap()
        app.buttons["Done"].tap()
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

    func testOnDeviceDictationCleanupRawToggleAndUndo() {
        let app = XCUIApplication()
        app.launchEnvironment["MONKEY_DICTATION_TEST_TRANSCRIPT"] = "um let's meet at 3, actually no, 4"
        app.launch()
        let editor = app.textViews["sample"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        let controls = app.descendants(matching: .any)
        let mic = controls["key.dictate"].firstMatch
        XCTAssertTrue(mic.waitForExistence(timeout: 8))

        // Open on-device dictation panel and cancel back to keyboard.
        mic.tap()
        let panel = controls["dictation.panel"].firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["Back to Monkey"].exists)
        app.buttons["Cancel dictation"].tap()
        XCTAssertTrue(mic.waitForExistence(timeout: 4))

        // Open dictation again, insert cleaned text, toggle raw/cleaned, then undo.
        mic.tap()
        XCTAssertTrue(panel.waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["dictation.mode"].exists)
        app.buttons["dictation.action"].tap()
        XCTAssertTrue(mic.waitForExistence(timeout: 4))
        let cleanedValue = editor.value as? String ?? ""
        XCTAssertTrue(
            cleanedValue.contains("4") && !cleanedValue.lowercased().contains("um"),
            "Expected cleaned dictation text, got: \(cleanedValue)"
        )

        let useRaw = app.buttons["Use raw transcript"]
        XCTAssertTrue(useRaw.waitForExistence(timeout: 4))
        useRaw.tap()
        XCTAssertEqual(editor.value as? String, "Um let's meet at 3, actually no, 4")

        let useCleaned = app.buttons["Use cleaned transcript"]
        XCTAssertTrue(useCleaned.waitForExistence(timeout: 4))
        useCleaned.tap()
        XCTAssertEqual(editor.value as? String, cleanedValue)

        let undo = app.buttons["Undo dictation"]
        XCTAssertTrue(undo.waitForExistence(timeout: 4))
        undo.tap()
        XCTAssertEqual(editor.value as? String, "")

        controls["key.m"].firstMatch.tap()
        XCTAssertEqual(editor.value as? String, "M")
    }

    func testDefaultCorrectionAndUndo() {
        let app = XCUIApplication()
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
        for key in ["d", "9", "n", "t", "space"] { tap(key) }
        XCTAssertEqual(editor.value as? String, "Teh don't ")
        tap("delete")
        XCTAssertEqual(editor.value as? String, "Teh d9nt")
        for key in ["space", "i", "space"] { tap(key) }
        XCTAssertEqual(editor.value as? String, "Teh d9nt I ")
        tap("delete")
        XCTAssertEqual(editor.value as? String, "Teh d9nt i")
        XCTAssertTrue(app.buttons["Hide keyboard"].exists)
    }

    func testCorrectBeforeHeldPunctuationAndUndo() {
        let app = XCUIApplication()
        app.launch()
        let editor = app.textViews["sample"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        func key(_ id: String) -> XCUIElement {
            app.descendants(matching: .any)["key." + id].firstMatch
        }
        for k in "doesnt" { key(String(k)).tap() }
        key("m").press(forDuration: 0.5)
        XCTAssertEqual(editor.value as? String, "Doesn't?")
        key("delete").tap()
        XCTAssertEqual(editor.value as? String, "Doesnt")
    }

    func testExplicitCorrectionOptOut() {
        let app = XCUIApplication()
        app.launchArguments = ["-autoCorrect", "NO"]
        app.launch()
        let editor = app.textViews["sample"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        for k in ["t", "e", "h", "space"] { app.descendants(matching: .any)["key." + k].firstMatch.tap() }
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

    func testSwipeStartingBetweenKeys() {
        let app = XCUIApplication()
        app.launch()
        let editor = app.textViews["sample"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        func key(_ name: String) -> XCUIElement {
            app.descendants(matching: .any)["key." + name].firstMatch
        }
        let center = CGVector(dx: 0.5, dy: 0.5)

        // 1. Gap between two adjacent letter keys (right edge of R -> O = "To").
        key("r").coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5)).press(
            forDuration: 0.05, thenDragTo: key("o").coordinate(withNormalizedOffset: center),
            withVelocity: .default, thenHoldForDuration: 0
        )
        XCTAssertEqual(editor.value as? String, "To")

        // 2. Gap between B and Space right after a word (bottom edge of B -> Y = "by").
        key("b").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.96)).press(
            forDuration: 0.05, thenDragTo: key("y").coordinate(withNormalizedOffset: center),
            withVelocity: .default, thenHoldForDuration: 0
        )
        XCTAssertEqual(editor.value as? String, "To by")

        // 3. Top edge of Space directly under B -> Y = "by".
        app.buttons["Clear"].tap()
        key("b").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1.05)).press(
            forDuration: 0.05, thenDragTo: key("y").coordinate(withNormalizedOffset: center),
            withVelocity: .default, thenHoldForDuration: 0
        )
        XCTAssertEqual(editor.value as? String, "By")

        // 4. Breathing gap between Shift and Z -> O = "So" / "Zoo" (must decode a word without toggling Shift).
        app.buttons["Clear"].tap()
        key("shift").coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).press(
            forDuration: 0.05, thenDragTo: key("o").coordinate(withNormalizedOffset: center),
            withVelocity: .default, thenHoldForDuration: 0
        )
        XCTAssertFalse(((editor.value as? String) ?? "").isEmpty, "Swipe from Shift/Z gap should insert a word")

        // 5. Gap below M (top edge of period) -> Y = "My".
        app.buttons["Clear"].tap()
        key("m").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1.05)).press(
            forDuration: 0.05, thenDragTo: key("y").coordinate(withNormalizedOffset: center),
            withVelocity: .default, thenHoldForDuration: 0
        )
        XCTAssertEqual(editor.value as? String, "My")

        // 6. Breathing gap between M and Delete -> Y = "my" without deleting existing text.
        key("delete").coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.5)).press(
            forDuration: 0.05, thenDragTo: key("y").coordinate(withNormalizedOffset: center),
            withVelocity: .default, thenHoldForDuration: 0
        )
        XCTAssertEqual(editor.value as? String, "My my")

        // 7. Tapping the Delete breathing gap still deletes (deferred backspace preserves tap forgiveness).
        key("delete").coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.5)).tap()
        XCTAssertEqual(editor.value as? String, "My")
    }

    func testConsecutiveBackToBackSwipes() {
        let app = XCUIApplication()
        app.launch()
        let editor = app.textViews["sample"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        func key(_ name: String) -> XCUIElement {
            app.descendants(matching: .any)["key." + name].firstMatch
        }
        let center = CGVector(dx: 0.5, dy: 0.5)
        func quickSwipe(_ from: String, offset: CGVector = CGVector(dx: 0.5, dy: 0.5), to: String) {
            key(from).coordinate(withNormalizedOffset: offset).press(
                forDuration: 0.02, thenDragTo: key(to).coordinate(withNormalizedOffset: center),
                withVelocity: .fast, thenHoldForDuration: 0
            )
        }

        // Rapid back-to-back swipes mixing standard words, bottom-row starts right after a swipe,
        // and short adjacent-key words.
        quickSwipe("t", to: "o")
        XCTAssertEqual(editor.value as? String, "To")
        quickSwipe("b", offset: CGVector(dx: 0.5, dy: 0.85), to: "y")
        XCTAssertEqual(editor.value as? String, "To by")
        quickSwipe("w", offset: CGVector(dx: 0.72, dy: 0.5), to: "e")
        XCTAssertEqual(editor.value as? String, "To by we")
        quickSwipe("m", offset: CGVector(dx: 0.5, dy: 0.85), to: "y")
        XCTAssertEqual(editor.value as? String, "To by we my")
        quickSwipe("h", to: "i")
        XCTAssertEqual(editor.value as? String, "To by we my hi")
    }

    func testKeyboardSettings() {
        let app = XCUIApplication()
        app.launch()
        let settings = app.buttons["Keyboard settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        settings.tap()
        let numbers = app.switches["Number row"]
        app.buttons["Short"].tap()
        XCTAssertTrue(numbers.exists)
        numbers.tap()
        let classic = app.buttons["Classic"]
        XCTAssertTrue(classic.waitForExistence(timeout: 3))
        classic.tap()
        app.buttons["Feedback"].tap()
        XCTAssertTrue(app.switches["Key preview"].exists)
        app.buttons["Firm"].tap()
        app.buttons["Fast"].tap()
        app.buttons["Done"].tap()
        let all = app.descendants(matching: .any)
        XCTAssertFalse(all["key.1"].exists)
        all["key.m"].firstMatch.press(forDuration: 0.4)
        XCTAssertEqual(app.textViews["sample"].value as? String, "?")
        settings.tap()
        XCTAssertTrue(app.buttons["Short"].isSelected)
        XCTAssertTrue(app.buttons["Classic"].isSelected)
        app.buttons["Adaptive"].tap()
        app.buttons["Standard"].tap()
        numbers.tap()
        app.buttons["Feedback"].tap()
        XCTAssertTrue(app.buttons["Firm"].isSelected)
        app.buttons["Light"].tap()
        app.buttons["Normal"].tap()
        app.buttons["Done"].tap()
        XCTAssertTrue(all["key.1"].waitForExistence(timeout: 3))
    }

    func testPeriodPickerSlideAndSettingsPersistAcrossRelaunch() {
        let app = XCUIApplication()
        app.launch()
        let editor = app.textViews["sample"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        let all = app.descendants(matching: .any)
        let period = all["key.."].firstMatch
        XCTAssertTrue(period.waitForExistence(timeout: 4))
        // Hold period and release without sliding -> inserts default '?'.
        period.press(forDuration: 0.55)
        XCTAssertEqual(editor.value as? String, "?")
        // Hold period and slide right to '!' in the picker.
        let origin = period.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let rightCell = period.coordinate(withNormalizedOffset: CGVector(dx: 1.35, dy: -0.6))
        origin.press(forDuration: 0.55, thenDragTo: rightCell, withVelocity: .default, thenHoldForDuration: 0.05)
        XCTAssertEqual(editor.value as? String, "?!")

        // Verify settings persist across relaunch.
        let settings = app.buttons["Keyboard settings"]
        settings.tap()
        app.buttons["Short"].tap()
        app.buttons["Done"].tap()
        app.terminate()
        app.launch()
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        settings.tap()
        XCTAssertTrue(app.buttons["Short"].isSelected)
        // Restore Standard for subsequent tests.
        app.buttons["Standard"].tap()
        app.buttons["Done"].tap()
    }

    func testKeyboardHeightSettingResizesKeys() {
        let app = XCUIApplication()
        app.launch()
        let settings = app.buttons["Keyboard settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        let key = app.descendants(matching: .any)["key.q"].firstMatch
        var tops = [CGFloat]()
        var heights = [CGFloat]()
        for choice in ["Short", "Standard", "Tall"] {
            settings.tap()
            app.buttons[choice].tap()
            app.buttons["Done"].tap()
            XCTAssertTrue(key.waitForExistence(timeout: 3))
            tops.append(key.frame.minY)
            heights.append(key.frame.height)
        }
        settings.tap()
        app.buttons["Standard"].tap()
        app.buttons["Done"].tap()
        XCTAssertEqual(tops, tops.sorted(by: >), "A taller keyboard starts higher on screen")
        XCTAssertEqual(Set(tops).count, 3)
        XCTAssertEqual(heights, heights.sorted(), "A taller keyboard has taller keys")
        XCTAssertEqual(Set(heights).count, 3)
    }

    func testTapsBetweenKeysAlwaysRegister() {
        let app = XCUIApplication()
        app.launch()
        let editor = app.textViews["sample"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))

        func key(_ id: String) -> XCUIElement {
            app.descendants(matching: .any)["key." + id].firstMatch
        }

        func clearIfNeeded() {
            if app.buttons["Clear"].exists { app.buttons["Clear"].tap() }
        }

        // 1. Tap in the outer left dead zone beside A -> must register 'A'.
        let keyA = key("a")
        XCTAssertTrue(keyA.waitForExistence(timeout: 5))
        keyA.coordinate(withNormalizedOffset: CGVector(dx: -0.25, dy: 0.5)).tap()
        XCTAssertEqual(editor.value as? String, "A", "Outer left dead zone beside A dropped tap")

        // 2. Tap in the outer right dead zone beside L -> must register 'l'.
        key("l").coordinate(withNormalizedOffset: CGVector(dx: 1.25, dy: 0.5)).tap()
        XCTAssertEqual(editor.value as? String, "Al", "Outer right dead zone beside L dropped tap")

        clearIfNeeded()

        // 3. Disambiguated border tap: type "th", then tap right edge of W (routes to E).
        key("t").tap()
        key("h").tap()
        key("w").coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.5)).tap()
        XCTAssertEqual(editor.value as? String, "The", "Disambiguated border tap between W and E dropped tap")

        clearIfNeeded()

        // 4. Breathing gap between Shift and Z (inside Shift's frame, closer to Z's cap -> routes to Z).
        key("shift").coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
        XCTAssertEqual(editor.value as? String, "Z", "Gap between Shift and Z dropped tap")

        // 5. Breathing gap between M and Delete (inside Delete's frame, closer to M's cap -> routes to M).
        key("delete").coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5)).tap()
        XCTAssertEqual(editor.value as? String, "Zm", "Gap between M and Delete dropped tap")

        clearIfNeeded()

        // 6. Disambiguated vertical border tap: type "forg", then tap lower edge of 8 (routes to I).
        for ch in ["f", "o", "r", "g"] { key(ch).tap() }
        key("8").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.90)).tap()
        XCTAssertEqual(editor.value as? String, "Forgi", "Lower edge of 8 mid-word dropped tap")

        clearIfNeeded()

        // 7. Every seam between adjacent keys (horizontal, vertical, diagonal) must insert a character.
        let seamPairs: [(String, CGVector)] = [
            ("q", CGVector(dx: 0.99, dy: 0.5)),
            ("w", CGVector(dx: 0.01, dy: 0.5)),
            ("d", CGVector(dx: 0.5, dy: 0.99)),
            ("f", CGVector(dx: 0.5, dy: 0.01)),
            ("s", CGVector(dx: 0.99, dy: 0.99)),
        ]
        var expectedCount = 0
        for (id, offset) in seamPairs {
            key(id).coordinate(withNormalizedOffset: offset).tap()
            expectedCount += 1
            let text = (editor.value as? String) ?? ""
            XCTAssertEqual(text.count, expectedCount, "Seam tap at \(id) \(offset) dropped (text='\(text)')")
        }

        // 8. A small rolled tap starting in an inter-key seam still registers a character.
        clearIfNeeded()
        let seamStart = key("g").coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5))
        let seamRoll = key("g").coordinate(withNormalizedOffset: CGVector(dx: 1.25, dy: 0.5))
        seamStart.press(forDuration: 0.02, thenDragTo: seamRoll, withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertFalse(((editor.value as? String) ?? "").isEmpty, "Small rolled tap across inter-key seam dropped")
    }

    func testLearnMisspelledWordAndEditInDictionary() {
        let app = XCUIApplication()
        app.launchArguments = ["-resetUserDictionary", "YES"]
        app.launch()
        let editor = app.textViews["sample"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))

        func tapKey(_ id: String) {
            app.descendants(matching: .any)["key." + id].firstMatch.tap()
        }

        // Type an unknown word and explicitly select the quoted literal word in the suggestion bar.
        for ch in "zorgblat" { tapKey(String(ch)) }
        let keepLiteral = app.buttons["completion.0"]
        XCTAssertTrue(keepLiteral.waitForExistence(timeout: 4))
        XCTAssertEqual(keepLiteral.label, "Keep Zorgblat")
        keepLiteral.tap()
        XCTAssertEqual(editor.value as? String, "Zorgblat ")

        // Typing its prefix now autocompletes the learned word.
        for ch in "zorg" { tapKey(String(ch)) }
        let suggestion = app.buttons["completion.1"]
        XCTAssertTrue(suggestion.waitForExistence(timeout: 4))
        XCTAssertEqual(suggestion.label, "Insert zorgblat")
        suggestion.tap()
        XCTAssertEqual(editor.value as? String, "Zorgblat zorgblat ")

        // Open the Dictionary in the app, verify the learned word, add a word, edit one, and delete one.
        let openDictionary = app.buttons["openDictionary"]
        XCTAssertTrue(openDictionary.waitForExistence(timeout: 4))
        openDictionary.tap()

        let learnedRow = app.buttons["dictionary.word.zorgblat"]
        XCTAssertTrue(learnedRow.waitForExistence(timeout: 4))

        let addField = app.textFields["dictionary.addField"]
        XCTAssertTrue(addField.waitForExistence(timeout: 4))
        addField.tap()
        addField.typeText("quuxify")
        app.buttons["dictionary.addButton"].tap()
        let addedRow = app.buttons["dictionary.word.quuxify"]
        XCTAssertTrue(addedRow.waitForExistence(timeout: 4))

        // Edit "zorgblat" to "Zorgblat".
        learnedRow.tap()
        let editAlert = app.alerts["Edit word"]
        XCTAssertTrue(editAlert.waitForExistence(timeout: 4))
        let alertField = editAlert.textFields.firstMatch
        alertField.tap()
        let clearString = String(repeating: XCUIKeyboardKey.delete.rawValue, count: 12)
        alertField.typeText(clearString + "Zorgblat")
        editAlert.buttons["Save"].tap()
        XCTAssertTrue(app.buttons["dictionary.word.Zorgblat"].waitForExistence(timeout: 4))

        // Delete "quuxify" via swipe-to-delete.
        addedRow.swipeLeft()
        let deleteButton = app.buttons["Delete"]
        XCTAssertTrue(deleteButton.waitForExistence(timeout: 4))
        deleteButton.tap()
        XCTAssertFalse(addedRow.exists)

        // Close Dictionary and verify the edited capitalization takes effect in the playground.
        app.buttons["dictionary.done"].tap()
        app.buttons["Clear"].tap()
        for ch in "hi " { tapKey(ch == " " ? "space" : String(ch)) }
        for ch in "zorg" { tapKey(String(ch)) }
        XCTAssertTrue(suggestion.waitForExistence(timeout: 4))
        XCTAssertEqual(suggestion.label, "Insert Zorgblat")

        // Clean up dictionary state for subsequent runs.
        openDictionary.tap()
        let clearAll = app.buttons["dictionary.clearAll"]
        XCTAssertTrue(clearAll.waitForExistence(timeout: 4))
        clearAll.tap()
        let confirmRemove = app.buttons["Remove All Words"]
        XCTAssertTrue(confirmRemove.waitForExistence(timeout: 4))
        confirmRemove.tap()
        XCTAssertTrue(app.staticTexts["No saved words"].waitForExistence(timeout: 4))
        app.buttons["dictionary.done"].tap()
    }

    func testVersionAndBuildVisibleInSetupAndSettings() {
        let app = XCUIApplication()
        app.launch()

        let setupButton = app.buttons["Set Up"]
        XCTAssertTrue(setupButton.waitForExistence(timeout: 8))
        setupButton.tap()

        let versionRow = app.descendants(matching: .any)["about.version"].firstMatch
        let buildRow = app.descendants(matching: .any)["about.build"].firstMatch
        for _ in 0..<5 where !buildRow.exists {
            app.swipeUp()
        }
        XCTAssertTrue(versionRow.waitForExistence(timeout: 4))
        XCTAssertTrue(buildRow.waitForExistence(timeout: 4))

        let versionText = (versionRow.value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let buildText = (buildRow.value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        XCTAssertFalse(versionText.isEmpty, "Version row should display a version string")
        XCTAssertNotEqual(versionText, "Unknown")
        XCTAssertFalse(buildText.isEmpty, "Build row should display a build number")
        XCTAssertNotEqual(buildText, "Unknown")

        app.buttons["Done"].tap()

        let settings = app.buttons["Keyboard settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        settings.tap()
        app.buttons["Typing"].tap()

        let settingsVersion = app.staticTexts["settings.version"]
        XCTAssertTrue(settingsVersion.waitForExistence(timeout: 4))
        XCTAssertEqual(settingsVersion.label, "Version \(versionText) (\(buildText))")
        app.buttons["Done"].tap()
    }

    func testToolbarRowButtonsRespondToEdgeAndSeamTaps() {
        let app = XCUIApplication()
        app.launchEnvironment["MONKEY_DICTATION_TEST_TRANSCRIPT"] = "testing toolbar"
        app.launch()
        let editor = app.textViews["sample"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        let controls = app.descendants(matching: .any)

        // 1. Settings responds to a tap at its very top edge.
        let settings = app.buttons["Keyboard settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        settings.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.02)).tap()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 4))
        app.buttons["Done"].tap()

        // 2. Dictate responds to a tap at its upper-right edge without Dismiss stealing it.
        let mic = controls["key.dictate"].firstMatch
        XCTAssertTrue(mic.waitForExistence(timeout: 4))
        mic.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.02)).tap()
        let panel = controls["dictation.panel"].firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 4))
        app.buttons["Cancel dictation"].tap()
        XCTAssertTrue(mic.waitForExistence(timeout: 4))

        // 3. Suggestion bar button responds to a tap at its very top seam.
        for key in ["h", "e", "l"] {
            controls["key." + key].firstMatch.tap()
        }
        let complete = app.buttons["Insert Hello"]
        XCTAssertTrue(complete.waitForExistence(timeout: 4))
        complete.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02)).tap()
        XCTAssertEqual(editor.value as? String, "Hello ")

        // 4. Paste responds to an edge tap and rescued outer-margin / top-seam taps without falling through to Paste help.
        app.buttons["Copy"].tap()
        app.buttons["Clear"].tap()
        let paste = controls["pasteText"].firstMatch
        XCTAssertTrue(paste.waitForExistence(timeout: 4))
        paste.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["Clear"].waitForExistence(timeout: 4))
        XCTAssertEqual(editor.value as? String, "Hello ")

        // Rescued outer left margin (left of Paste's frame) and top 2pt strip above Paste.
        app.buttons["Clear"].tap()
        paste.coordinate(withNormalizedOffset: CGVector(dx: -0.08, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["Clear"].waitForExistence(timeout: 4), "Outer left margin tap beside Paste should paste")
        XCTAssertEqual(editor.value as? String, "Hello ")

        app.buttons["Clear"].tap()
        paste.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: -0.03)).tap()
        XCTAssertTrue(app.buttons["Clear"].waitForExistence(timeout: 4), "Top-seam tap above Paste should paste")
        XCTAssertEqual(editor.value as? String, "Hello ")

        app.buttons["Clear"].tap()
        paste.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1.008)).tap()
        XCTAssertTrue(app.buttons["Clear"].waitForExistence(timeout: 4), "Bottom-seam tap below Paste should paste")
        XCTAssertEqual(editor.value as? String, "Hello ")
    }
}
