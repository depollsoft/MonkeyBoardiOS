import XCTest

@MainActor
private func waitFor(_ element: XCUIElement, timeout: TimeInterval = 4) -> Bool {
    element.exists || element.waitForExistence(timeout: timeout)
}

@MainActor
private enum SharedAppSession {
    static var app: XCUIApplication?
    static let defaultLaunchArguments = ["-uiTesting", "YES", "-resetUITestState", "YES", "-resetUserDictionary", "YES"]
    static let defaultLaunchEnvironment = [
        "MONKEY_DICTATION_TEST_TRANSCRIPT": "um let's meet at 3, actually no, 4"
    ]

    static func launchOrReset(file: StaticString = #filePath, line: UInt = #line) -> XCUIApplication {
        if let existing = app, existing.state == .runningForeground {
            let reset = existing.buttons["uiTest.reset"]
            if reset.isHittable {
                reset.tap()
                let editor = existing.textViews["sample"]
                if (editor.value as? String)?.isEmpty == true {
                    return existing
                }
            }
            existing.terminate()
            app = nil
        }
        let fresh = XCUIApplication()
        fresh.launchArguments = defaultLaunchArguments
        fresh.launchEnvironment = defaultLaunchEnvironment
        fresh.launch()
        app = fresh
        let editor = fresh.textViews["sample"]
        XCTAssertTrue(waitFor(editor, timeout: 15), file: file, line: line)
        return fresh
    }

    static func launchIsolated(
        arguments: [String] = [],
        environment: [String: String] = [:],
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> XCUIApplication {
        invalidate()
        let fresh = XCUIApplication()
        fresh.launchArguments = ["-uiTesting", "YES"] + arguments
        fresh.launchEnvironment = environment
        fresh.launch()
        let editor = fresh.textViews["sample"]
        XCTAssertTrue(waitFor(editor, timeout: 15), file: file, line: line)
        return fresh
    }

    static func invalidate() {
        app?.terminate()
        app = nil
    }
}

@MainActor
private final class KeyboardDriver {
    let app: XCUIApplication
    let editor: XCUIElement
    private var frames = [String: CGRect]()
    private lazy var origin = app.coordinate(withNormalizedOffset: .zero)

    init(app: XCUIApplication) {
        self.app = app
        self.editor = app.textViews["sample"]
    }

    @discardableResult
    func refreshFrames(
        waitForLexicon: Bool = false,
        timeout: TimeInterval = 12,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> [String: CGRect] {
        let probe = app.otherElements["uiTest.keyFrames"]
        let deadline = Date().addingTimeInterval(timeout)
        var parsed = [String: CGRect]()
        var lexiconReady = false
        while true {
            if let raw = probe.value as? String, !raw.isEmpty {
                parsed.removeAll(keepingCapacity: true)
                for item in raw.split(separator: "\n") {
                    let parts = item.split(separator: "\t", maxSplits: 1)
                    guard parts.count == 2 else { continue }
                    let key = String(parts[0])
                    if key == "lexicon" {
                        lexiconReady = parts[1] == "1"
                        continue
                    }
                    let nums = parts[1].split(separator: ",").compactMap { Double($0) }
                    if nums.count == 4 {
                        parsed[key] = CGRect(x: nums[0], y: nums[1], width: nums[2], height: nums[3])
                    }
                }
                if !parsed.isEmpty && (!waitForLexicon || lexiconReady) {
                    frames = parsed
                    return parsed
                }
            }
            if Date() >= deadline {
                XCTFail(
                    "Timed out reading uiTest.keyFrames (lexiconReady=\(lexiconReady), keys=\(parsed.count))",
                    file: file, line: line
                )
                frames = parsed
                return parsed
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
    }

    func invalidateFrames() {
        frames.removeAll(keepingCapacity: true)
    }

    func frame(for id: String, file: StaticString = #filePath, line: UInt = #line) -> CGRect {
        let fullID = (id.hasPrefix("key.") || id == "pasteText" || id.hasPrefix("completion.")) ? id : "key." + id
        if let cached = frames[fullID] { return cached }
        refreshFrames(file: file, line: line)
        if let found = frames[fullID] { return found }
        let element = fullID == "pasteText" ? app.otherElements[fullID].firstMatch : app.keys[fullID].firstMatch
        XCTAssertTrue(waitFor(element, timeout: 4), "Missing key \(fullID)", file: file, line: line)
        let rect = element.frame
        frames[fullID] = rect
        return rect
    }

    func coordinate(
        for id: String,
        offset: CGVector = CGVector(dx: 0.5, dy: 0.5),
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> XCUICoordinate {
        let rect = frame(for: id, file: file, line: line)
        return origin.withOffset(CGVector(
            dx: rect.minX + rect.width * offset.dx,
            dy: rect.minY + rect.height * offset.dy
        ))
    }

    func tapKey(
        _ id: String,
        offset: CGVector = CGVector(dx: 0.5, dy: 0.5),
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        coordinate(for: id, offset: offset, file: file, line: line).tap()
    }

    func typeKeys(_ keys: [String], file: StaticString = #filePath, line: UInt = #line) {
        for id in keys {
            tapKey(id, file: file, line: line)
        }
    }

    func typeWord(_ word: String, file: StaticString = #filePath, line: UInt = #line) {
        for ch in word {
            tapKey(ch == " " ? "space" : String(ch), file: file, line: line)
        }
    }

    func holdKey(
        _ id: String,
        duration: TimeInterval = 0.5,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        coordinate(for: id, file: file, line: line).press(forDuration: duration)
    }

    func swipe(
        from: String,
        fromOffset: CGVector = CGVector(dx: 0.5, dy: 0.5),
        to: String,
        toOffset: CGVector = CGVector(dx: 0.5, dy: 0.5),
        holdDuration: TimeInterval = 0.01,
        velocity: XCUIGestureVelocity = .fast,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let start = coordinate(for: from, offset: fromOffset, file: file, line: line)
        let end = coordinate(for: to, offset: toOffset, file: file, line: line)
        start.press(forDuration: holdDuration, thenDragTo: end, withVelocity: velocity, thenHoldForDuration: 0)
    }

    func clearEditorIfNeeded() {
        let clear = app.buttons["Clear"]
        if clear.exists { clear.tap() }
    }

    func assertEditor(
        _ expected: String,
        timeout: TimeInterval = 4,
        _ message: String = "",
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        if (editor.value as? String) == expected { return }
        let predicate = NSPredicate(format: "value == %@", expected)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: editor)
        let result = XCTWaiter.wait(for: [expectation], timeout: timeout)
        if result != .completed {
            XCTAssertEqual(editor.value as? String, expected, message, file: file, line: line)
        }
    }

    func assertEditorNonEmpty(
        timeout: TimeInterval = 4,
        _ message: String = "",
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let current = (editor.value as? String) ?? ""
        if !current.isEmpty { return }
        let predicate = NSPredicate(format: "value != '' AND value != nil")
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: editor)
        let result = XCTWaiter.wait(for: [expectation], timeout: timeout)
        if result != .completed {
            XCTAssertFalse(((editor.value as? String) ?? "").isEmpty, message, file: file, line: line)
        }
    }
}

@MainActor
final class KeyboardCoreUITests: XCTestCase {
    private func makeDriver(waitForLexicon: Bool = false) -> KeyboardDriver {
        let app = SharedAppSession.launchOrReset()
        let driver = KeyboardDriver(app: app)
        driver.refreshFrames(waitForLexicon: waitForLexicon)
        return driver
    }

    func testTapsHoldsAndEditing() {
        let kb = makeDriver()
        let app = kb.app

        kb.tapKey("m")
        kb.holdKey("n", duration: 0.5)
        kb.holdKey("m", duration: 0.5)
        kb.holdKey("c", duration: 0.5)
        kb.holdKey("v", duration: 0.5)
        kb.assertEditor("M!?':")
        kb.typeKeys(["delete", "1", ",", ".", "space", "a"])
        kb.assertEditor("M!?'1,. A")
        kb.tapKey("123")
        kb.invalidateFrames()
        kb.tapKey("#+=")
        kb.invalidateFrames()
        kb.tapKey("~")
        kb.tapKey("abc")
        kb.invalidateFrames()
        kb.tapKey("b")
        kb.assertEditor("M!?'1,. A~b")
        app.buttons["Copy"].tap()
        app.buttons["Clear"].tap()
        kb.invalidateFrames()
        kb.tapKey("pasteText")
        XCTAssertTrue(waitFor(app.buttons["Clear"], timeout: 4))
        kb.assertEditor("M!?'1,. A~b")
        app.buttons["Clear"].tap()
        kb.holdKey("f", duration: 0.5)
        kb.holdKey("h", duration: 0.5)
        kb.assertEditor("_-")
        // Holding period opens the Gboard-style punctuation picker (default '?').
        kb.holdKey(".", duration: 0.5)
        kb.assertEditor("_-?")
        kb.tapKey("delete")
        kb.holdKey("123", duration: 0.6)
        let typing = app.buttons["Typing"]
        XCTAssertTrue(waitFor(typing, timeout: 4))
        typing.tap()
        XCTAssertTrue(waitFor(app.switches["Swipe typing"], timeout: 3))
        XCTAssertTrue(app.switches["Auto-Correction"].exists)
        app.buttons["Layout"].tap()
        app.buttons["Toolbar"].tap()
        app.buttons["Done"].tap()
        kb.invalidateFrames()
        kb.tapKey("m")
        kb.assertEditor("_-m")
        kb.holdKey("123", duration: 0.6)
        let outerEdges = app.buttons["Outer edges"]
        XCTAssertTrue(waitFor(outerEdges, timeout: 4))
        outerEdges.tap()
        app.buttons["Done"].tap()
    }

    func testCompleteThenPunctuate() {
        let kb = makeDriver(waitForLexicon: true)
        let app = kb.app

        kb.typeKeys(["h", "e", "l"])
        let complete = app.buttons["completion.1"]
        XCTAssertTrue(waitFor(complete, timeout: 4))
        XCTAssertEqual(complete.label, "Insert Hello")
        complete.tap()
        kb.assertEditor("Hello ")
        kb.holdKey("n", duration: 0.5)
        kb.assertEditor("Hello!")
    }

    func testDefaultCorrectionAndUndo() {
        let kb = makeDriver(waitForLexicon: true)
        let app = kb.app

        kb.typeKeys(["t", "e", "h", "space"])
        kb.assertEditor("The ")
        kb.tapKey("delete")
        kb.assertEditor("Teh")
        kb.tapKey("space")
        kb.assertEditor("Teh ")
        kb.typeKeys(["d", "9", "n", "t", "space"])
        kb.assertEditor("Teh don't ")
        kb.tapKey("delete")
        kb.assertEditor("Teh d9nt")
        kb.typeKeys(["space", "i", "space"])
        kb.assertEditor("Teh d9nt I ")
        kb.tapKey("delete")
        kb.assertEditor("Teh d9nt i")
        XCTAssertTrue(app.buttons["Hide keyboard"].exists)
    }

    func testCorrectBeforeHeldPunctuationAndUndo() {
        let kb = makeDriver(waitForLexicon: true)

        kb.typeWord("doesnt")
        kb.holdKey("m", duration: 0.5)
        kb.assertEditor("Doesn't?")
        kb.tapKey("delete")
        kb.assertEditor("Doesnt")
    }

    func testSwipeAlternativesAndDelete() {
        let kb = makeDriver(waitForLexicon: true)
        let app = kb.app

        kb.swipe(from: "t", to: "o")
        kb.assertEditor("To")
        let replaceToo = app.buttons["Replace with Too"]
        XCTAssertTrue(waitFor(replaceToo, timeout: 4))
        replaceToo.tap()
        kb.assertEditor("Too")
        kb.swipe(from: "h", to: "i")
        kb.assertEditor("Too hi")
        kb.tapKey("delete")
        kb.assertEditor("Too")
        kb.holdKey("n", duration: 0.5)
        kb.assertEditor("Too!")
    }

    func testSwipeStartingBetweenKeys() {
        let kb = makeDriver(waitForLexicon: true)
        let app = kb.app

        // 1. Gap between two adjacent letter keys (right edge of R -> O = "To").
        kb.swipe(from: "r", fromOffset: CGVector(dx: 0.99, dy: 0.5), to: "o")
        kb.assertEditor("To")

        // 2. Gap between B and Space right after a word (bottom edge of B -> Y = "by").
        kb.swipe(from: "b", fromOffset: CGVector(dx: 0.5, dy: 0.96), to: "y")
        kb.assertEditor("To by")

        // 3. Top edge of Space directly under B -> Y = "by".
        app.buttons["Clear"].tap()
        kb.swipe(from: "b", fromOffset: CGVector(dx: 0.5, dy: 1.05), to: "y")
        kb.assertEditor("By")

        // 4. Breathing gap between Shift and Z -> O = "So" / "Zoo" (must decode a word without toggling Shift).
        app.buttons["Clear"].tap()
        kb.swipe(from: "shift", fromOffset: CGVector(dx: 0.94, dy: 0.5), to: "o")
        kb.assertEditorNonEmpty("Swipe from Shift/Z gap should insert a word")

        // 5. Gap below M (top edge of period) -> Y = "My".
        app.buttons["Clear"].tap()
        kb.swipe(from: "m", fromOffset: CGVector(dx: 0.5, dy: 1.05), to: "y")
        kb.assertEditor("My")

        // 6. Breathing gap between M and Delete -> Y = "my" without deleting existing text.
        kb.swipe(from: "delete", fromOffset: CGVector(dx: 0.06, dy: 0.5), to: "y")
        kb.assertEditor("My my")

        // 7. Tapping the Delete breathing gap still deletes (deferred backspace preserves tap forgiveness).
        kb.tapKey("delete", offset: CGVector(dx: 0.06, dy: 0.5))
        kb.assertEditor("My")
    }

    func testConsecutiveBackToBackSwipes() {
        let kb = makeDriver(waitForLexicon: true)

        // Rapid back-to-back swipes mixing standard words, bottom-row starts right after a swipe,
        // and short adjacent-key words.
        kb.swipe(from: "t", to: "o")
        kb.assertEditor("To")
        kb.swipe(from: "b", fromOffset: CGVector(dx: 0.5, dy: 0.85), to: "y")
        kb.assertEditor("To by")
        kb.swipe(from: "w", fromOffset: CGVector(dx: 0.72, dy: 0.5), to: "e")
        kb.assertEditor("To by we")
        kb.swipe(from: "m", fromOffset: CGVector(dx: 0.5, dy: 0.85), to: "y")
        kb.assertEditor("To by we my")
        kb.swipe(from: "h", to: "i")
        kb.assertEditor("To by we my hi")
    }
}

@MainActor
final class KeyboardFeaturesUITests: XCTestCase {
    private func makeDriver(waitForLexicon: Bool = false) -> KeyboardDriver {
        let app = SharedAppSession.launchOrReset()
        let driver = KeyboardDriver(app: app)
        driver.refreshFrames(waitForLexicon: waitForLexicon)
        return driver
    }

    func testOnDeviceDictationCleanupRawToggleAndUndo() {
        let kb = makeDriver()
        let app = kb.app
        let mic = app.keys["key.dictate"]
        XCTAssertTrue(waitFor(mic, timeout: 8))

        // Open on-device dictation panel and cancel back to keyboard.
        mic.tap()
        let panel = app.otherElements["dictation.panel"]
        XCTAssertTrue(waitFor(panel, timeout: 4))
        XCTAssertFalse(app.buttons["Back to Monkey"].exists)
        app.buttons["Cancel dictation"].tap()
        XCTAssertTrue(waitFor(mic, timeout: 4))

        // Open dictation again, insert cleaned text, toggle raw/cleaned, then undo.
        mic.tap()
        XCTAssertTrue(waitFor(panel, timeout: 4))
        XCTAssertTrue(app.buttons["dictation.mode"].exists)
        app.buttons["dictation.action"].tap()
        XCTAssertTrue(waitFor(mic, timeout: 12))
        let cleanedValue = kb.editor.value as? String ?? ""
        XCTAssertTrue(
            cleanedValue.contains("4") && !cleanedValue.lowercased().contains("um"),
            "Expected cleaned dictation text, got: \(cleanedValue)"
        )

        let useRaw = app.buttons["Use raw transcript"]
        XCTAssertTrue(waitFor(useRaw, timeout: 4))
        useRaw.tap()
        kb.assertEditor("Um let's meet at 3, actually no, 4")

        let useCleaned = app.buttons["Use cleaned transcript"]
        XCTAssertTrue(waitFor(useCleaned, timeout: 4))
        useCleaned.tap()
        kb.assertEditor(cleanedValue)

        let undo = app.buttons["Undo dictation"]
        XCTAssertTrue(waitFor(undo, timeout: 4))
        undo.tap()
        kb.assertEditor("")

        kb.tapKey("m")
        kb.assertEditor("M")
    }

    func testKeyboardSettings() {
        let kb = makeDriver()
        let app = kb.app
        let settings = app.buttons["Keyboard settings"]
        XCTAssertTrue(waitFor(settings, timeout: 8))
        settings.tap()
        let numbers = app.switches["Number row"]
        app.buttons["Short"].tap()
        XCTAssertTrue(numbers.exists)
        numbers.tap()
        let classic = app.buttons["Classic"]
        XCTAssertTrue(waitFor(classic, timeout: 3))
        classic.tap()
        app.buttons["Feedback"].tap()
        XCTAssertTrue(app.switches["Key preview"].exists)
        app.buttons["Firm"].tap()
        app.buttons["Fast"].tap()
        app.buttons["Done"].tap()
        XCTAssertFalse(app.keys["key.1"].exists)
        kb.invalidateFrames()
        kb.holdKey("m", duration: 0.4)
        kb.assertEditor("?")
        settings.tap()
        XCTAssertTrue(app.buttons["Short"].isSelected)
        XCTAssertTrue(app.buttons["Classic"].isSelected)
        numbers.tap()
        app.buttons["Feedback"].tap()
        XCTAssertTrue(app.buttons["Firm"].isSelected)
        app.buttons["Done"].tap()
        XCTAssertTrue(waitFor(app.keys["key.1"], timeout: 3))
    }

    func testKeyboardHeightSettingResizesKeys() {
        let kb = makeDriver()
        let app = kb.app
        let settings = app.buttons["Keyboard settings"]
        XCTAssertTrue(waitFor(settings, timeout: 8))
        let keyQ = app.keys["key.q"]
        var tops = [CGFloat]()
        var heights = [CGFloat]()
        for choice in ["Short", "Standard", "Tall"] {
            settings.tap()
            app.buttons[choice].tap()
            app.buttons["Done"].tap()
            XCTAssertTrue(waitFor(keyQ, timeout: 3))
            let rect = keyQ.frame
            tops.append(rect.minY)
            heights.append(rect.height)
        }
        XCTAssertEqual(tops, tops.sorted(by: >), "A taller keyboard starts higher on screen")
        XCTAssertEqual(Set(tops).count, 3)
        XCTAssertEqual(heights, heights.sorted(), "A taller keyboard has taller keys")
        XCTAssertEqual(Set(heights).count, 3)
    }

    func testLearnMisspelledWordAndEditInDictionary() {
        let kb = makeDriver(waitForLexicon: true)
        let app = kb.app

        // Type an unknown word and explicitly select the quoted literal word in the suggestion bar.
        kb.typeWord("zorgblat")
        let keepLiteral = app.buttons["completion.0"]
        XCTAssertTrue(waitFor(keepLiteral, timeout: 4))
        XCTAssertEqual(keepLiteral.label, "Keep Zorgblat")
        keepLiteral.tap()
        kb.assertEditor("Zorgblat ")

        // Typing its prefix now autocompletes the learned word.
        kb.typeWord("zorg")
        let suggestion = app.buttons["completion.1"]
        XCTAssertTrue(waitFor(suggestion, timeout: 4))
        XCTAssertEqual(suggestion.label, "Insert zorgblat")
        suggestion.tap()
        kb.assertEditor("Zorgblat zorgblat ")

        // Open the Dictionary in the app, verify the learned word, add a word, edit one, and delete one.
        let openDictionary = app.buttons["openDictionary"]
        XCTAssertTrue(waitFor(openDictionary, timeout: 4))
        openDictionary.tap()

        let learnedRow = app.buttons["dictionary.word.zorgblat"]
        XCTAssertTrue(waitFor(learnedRow, timeout: 4))

        let addField = app.textFields["dictionary.addField"]
        XCTAssertTrue(waitFor(addField, timeout: 4))
        addField.tap()
        addField.typeText("quuxify")
        app.buttons["dictionary.addButton"].tap()
        let addedRow = app.buttons["dictionary.word.quuxify"]
        XCTAssertTrue(waitFor(addedRow, timeout: 4))

        // Edit "zorgblat" to "Zorgblat".
        learnedRow.tap()
        let editAlert = app.alerts["Edit word"]
        XCTAssertTrue(waitFor(editAlert, timeout: 4))
        let alertField = editAlert.textFields.firstMatch
        alertField.tap()
        let clearString = String(repeating: XCUIKeyboardKey.delete.rawValue, count: 12)
        alertField.typeText(clearString + "Zorgblat")
        let saveButton = editAlert.buttons["Save"]
        XCTAssertTrue(waitFor(saveButton, timeout: 4))
        if !(saveButton.isEnabled && saveButton.isHittable) {
            let ready = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "enabled == true AND hittable == true"),
                object: saveButton
            )
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 4), .completed)
        }
        saveButton.tap()
        XCTAssertTrue(waitFor(app.buttons["dictionary.word.Zorgblat"], timeout: 4))

        // Delete "quuxify" via swipe-to-delete.
        addedRow.swipeLeft()
        let deleteButton = app.buttons["Delete"]
        XCTAssertTrue(waitFor(deleteButton, timeout: 4))
        deleteButton.tap()
        XCTAssertFalse(addedRow.exists)

        // Close Dictionary and verify the edited capitalization takes effect in the playground.
        app.buttons["dictionary.done"].tap()
        app.buttons["Clear"].tap()
        kb.invalidateFrames()
        kb.typeWord("hi ")
        kb.typeWord("zorg")
        XCTAssertTrue(waitFor(suggestion, timeout: 4))
        XCTAssertEqual(suggestion.label, "Insert Zorgblat")

        // Verify Clear Dictionary flow and clean up state.
        openDictionary.tap()
        let clearAll = app.buttons["dictionary.clearAll"]
        XCTAssertTrue(waitFor(clearAll, timeout: 4))
        clearAll.tap()
        let confirmRemove = app.buttons["Remove All Words"]
        XCTAssertTrue(waitFor(confirmRemove, timeout: 4))
        confirmRemove.tap()
        XCTAssertTrue(waitFor(app.staticTexts["No saved words"], timeout: 4))
        app.buttons["dictionary.done"].tap()
    }

    func testToolbarRowButtonsRespondToEdgeAndSeamTaps() {
        let kb = makeDriver(waitForLexicon: true)
        let app = kb.app

        // 1. Settings responds to a tap at its very top edge.
        let settings = app.buttons["Keyboard settings"]
        XCTAssertTrue(waitFor(settings, timeout: 8))
        settings.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.02)).tap()
        XCTAssertTrue(waitFor(app.buttons["Done"], timeout: 4))
        app.buttons["Done"].tap()

        // 2. Dictate responds to a tap at its upper-right edge without Dismiss stealing it.
        let mic = app.keys["key.dictate"]
        XCTAssertTrue(waitFor(mic, timeout: 4))
        kb.invalidateFrames()
        kb.tapKey("dictate", offset: CGVector(dx: 0.90, dy: 0.02))
        let panel = app.otherElements["dictation.panel"]
        XCTAssertTrue(waitFor(panel, timeout: 4))
        app.buttons["Cancel dictation"].tap()
        XCTAssertTrue(waitFor(mic, timeout: 4))

        // 3. Suggestion bar button responds to a tap at its very top seam.
        kb.invalidateFrames()
        kb.typeKeys(["h", "e", "l"])
        let complete = app.buttons["Insert Hello"]
        XCTAssertTrue(waitFor(complete, timeout: 4))
        complete.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02)).tap()
        kb.assertEditor("Hello ")

        // 4. Paste responds to an edge tap and rescued outer-margin / top-seam / bottom-seam taps
        //    without falling through to Paste help.
        let clear = app.buttons["Clear"]
        app.buttons["Copy"].tap()
        clear.tap()
        kb.assertEditor("")
        kb.invalidateFrames()

        let pasteCases: [(CGVector, String)] = [
            (CGVector(dx: 0.08, dy: 0.5), "Edge tap on Paste should paste"),
            (CGVector(dx: -0.08, dy: 0.5), "Outer left margin tap beside Paste should paste"),
            (CGVector(dx: 0.5, dy: -0.03), "Top-seam tap above Paste should paste"),
            (CGVector(dx: 0.5, dy: 1.008), "Bottom-seam tap below Paste should paste"),
        ]
        for (index, (offset, message)) in pasteCases.enumerated() {
            if index > 0 {
                clear.tap()
                kb.assertEditor("")
            }
            kb.tapKey("pasteText", offset: offset)
            XCTAssertTrue(waitFor(clear, timeout: 6), message)
            kb.assertEditor("Hello ", message)
        }
    }
}

@MainActor
final class KeyboardLaunchUITests: XCTestCase {
    private func makeDriver(waitForLexicon: Bool = false) -> KeyboardDriver {
        let app = SharedAppSession.launchOrReset()
        let driver = KeyboardDriver(app: app)
        driver.refreshFrames(waitForLexicon: waitForLexicon)
        return driver
    }

    func testExplicitCorrectionOptOut() {
        let app = SharedAppSession.launchIsolated(arguments: ["-resetUITestState", "YES", "-autoCorrect", "NO"])
        defer { app.terminate() }
        let kb = KeyboardDriver(app: app)
        kb.refreshFrames()

        kb.typeKeys(["t", "e", "h", "space"])
        kb.assertEditor("Teh ")
    }

    func testPeriodPickerSlideAndSettingsPersistAcrossRelaunch() {
        let app = SharedAppSession.launchIsolated(environment: SharedAppSession.defaultLaunchEnvironment)
        var handoffToShared = false
        defer {
            if handoffToShared {
                SharedAppSession.app = app
            } else {
                app.terminate()
            }
        }
        app.buttons["uiTest.reset"].tap()
        let kb = KeyboardDriver(app: app)
        kb.refreshFrames()

        // Hold period and release without sliding -> inserts default '?'.
        kb.holdKey(".", duration: 0.5)
        kb.assertEditor("?")

        // Hold period and slide right to '!' in the picker.
        let origin = kb.coordinate(for: ".", offset: CGVector(dx: 0.5, dy: 0.5))
        let rightCell = kb.coordinate(for: ".", offset: CGVector(dx: 1.35, dy: -0.6))
        origin.press(forDuration: 0.5, thenDragTo: rightCell, withVelocity: .default, thenHoldForDuration: 0.05)
        kb.assertEditor("?!")

        // Verify settings persist across relaunch.
        let settings = app.buttons["Keyboard settings"]
        settings.tap()
        app.buttons["Short"].tap()
        app.buttons["Done"].tap()
        app.terminate()
        app.launch()
        XCTAssertTrue(waitFor(settings, timeout: 10))
        settings.tap()
        XCTAssertTrue(app.buttons["Short"].isSelected)
        // Restore Standard for subsequent runs.
        app.buttons["Standard"].tap()
        app.buttons["Done"].tap()
        handoffToShared = true
    }

    func testTapsBetweenKeysAlwaysRegister() {
        let kb = makeDriver(waitForLexicon: true)

        // 1. Tap in the outer left dead zone beside A -> must register 'A'.
        kb.tapKey("a", offset: CGVector(dx: -0.25, dy: 0.5))
        kb.assertEditor("A", "Outer left dead zone beside A dropped tap")

        // 2. Tap in the outer right dead zone beside L -> must register 'l'.
        kb.tapKey("l", offset: CGVector(dx: 1.25, dy: 0.5))
        kb.assertEditor("Al", "Outer right dead zone beside L dropped tap")

        kb.clearEditorIfNeeded()

        // 3. Disambiguated border tap: type "th", then tap right edge of W (routes to E).
        kb.typeKeys(["t", "h"])
        kb.tapKey("w", offset: CGVector(dx: 0.90, dy: 0.5))
        kb.assertEditor("The", "Disambiguated border tap between W and E dropped tap")

        kb.clearEditorIfNeeded()

        // 4. Breathing gap between Shift and Z (inside Shift's frame, closer to Z's cap -> routes to Z).
        kb.tapKey("shift", offset: CGVector(dx: 0.98, dy: 0.5))
        kb.assertEditor("Z", "Gap between Shift and Z dropped tap")

        // 5. Breathing gap between M and Delete (inside Delete's frame, closer to M's cap -> routes to M).
        kb.tapKey("delete", offset: CGVector(dx: 0.02, dy: 0.5))
        kb.assertEditor("Zm", "Gap between M and Delete dropped tap")

        kb.clearEditorIfNeeded()

        // 6. Disambiguated vertical border tap: type "forg", then tap lower edge of 8 (routes to I).
        kb.typeKeys(["f", "o", "r", "g"])
        kb.tapKey("8", offset: CGVector(dx: 0.5, dy: 0.90))
        kb.assertEditor("Forgi", "Lower edge of 8 mid-word dropped tap")

        kb.clearEditorIfNeeded()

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
            kb.tapKey(id, offset: offset)
            expectedCount += 1
            let text = (kb.editor.value as? String) ?? ""
            XCTAssertEqual(text.count, expectedCount, "Seam tap at \(id) \(offset) dropped (text='\(text)')")
        }

        // 8. A small rolled tap starting in an inter-key seam still registers a character.
        kb.clearEditorIfNeeded()
        let seamStart = kb.coordinate(for: "g", offset: CGVector(dx: 0.95, dy: 0.5))
        let seamRoll = kb.coordinate(for: "g", offset: CGVector(dx: 1.25, dy: 0.5))
        seamStart.press(forDuration: 0.02, thenDragTo: seamRoll, withVelocity: .fast, thenHoldForDuration: 0)
        kb.assertEditorNonEmpty("Small rolled tap across inter-key seam dropped")
    }

    func testVersionAndBuildVisibleInSetupAndSettings() {
        let kb = makeDriver()
        let app = kb.app

        let setupButton = app.buttons["Set Up"]
        XCTAssertTrue(waitFor(setupButton, timeout: 8))
        setupButton.tap()

        let list = app.collectionViews.firstMatch
        XCTAssertTrue(waitFor(list, timeout: 4))
        let versionRow = list.descendants(matching: .any)["about.version"].firstMatch
        let buildRow = list.descendants(matching: .any)["about.build"].firstMatch
        let dragStart = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.90))
        let dragEnd = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08))
        dragStart.press(forDuration: 0.01, thenDragTo: dragEnd, withVelocity: .fast, thenHoldForDuration: 0.05)
        for _ in 0..<4 where !buildRow.exists {
            dragStart.press(forDuration: 0.01, thenDragTo: dragEnd, withVelocity: .fast, thenHoldForDuration: 0.05)
        }
        XCTAssertTrue(waitFor(versionRow, timeout: 4))
        XCTAssertTrue(buildRow.exists || buildRow.waitForExistence(timeout: 4))

        let versionText = (versionRow.value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let buildText = (buildRow.value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        XCTAssertFalse(versionText.isEmpty, "Version row should display a version string")
        XCTAssertNotEqual(versionText, "Unknown")
        XCTAssertFalse(buildText.isEmpty, "Build row should display a build number")
        XCTAssertNotEqual(buildText, "Unknown")

        app.buttons["Done"].tap()

        let settings = app.buttons["Keyboard settings"]
        XCTAssertTrue(waitFor(settings, timeout: 8))
        settings.tap()
        app.buttons["Typing"].tap()

        let settingsVersion = app.staticTexts["settings.version"]
        XCTAssertTrue(waitFor(settingsVersion, timeout: 4))
        XCTAssertEqual(settingsVersion.label, "Version \(versionText) (\(buildText))")
        app.buttons["Done"].tap()
    }
}
