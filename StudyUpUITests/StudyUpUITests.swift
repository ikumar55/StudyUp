import XCTest

final class StudyUpUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// Launches with an empty in-memory library. New cards only start when today's reminders have room,
    /// so these give reminders all day with plenty of room: tests don't then depend on the time of day,
    /// or on the simulator's own settings (shared with manual use). Launch arguments don't persist.
    private func launch(_ app: XCUIApplication, _ extra: [String] = []) {
        app.launchArguments = [
            "-inMemoryStore", "-reminderStartMinute", "0", "-reminderEndMinute", "1439",
            "-remindersPerDay", "20", "-cardsPerReminder", "10", "-newCardsPerDay", "10",
        ] + extra
        app.launch()
    }

    @MainActor
    func testStudyFlowWithSampleCards() throws {
        let app = XCUIApplication()
        launch(app)
        attachScreenshot("1-empty", app)

        app.buttons["Add Sample Cards"].tap()
        let topic = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'OS Fundamentals'")).firstMatch
        XCTAssertTrue(topic.waitForExistence(timeout: 5))
        attachScreenshot("2-home", app)

        topic.tap()
        let subfolder = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Memory'")).firstMatch
        XCTAssertTrue(subfolder.waitForExistence(timeout: 5))
        subfolder.tap()
        XCTAssertTrue(app.staticTexts["What is a page fault?"].waitForExistence(timeout: 5))
        attachScreenshot("3-folder", app)

        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Study now'")).firstMatch.tap()
        XCTAssertTrue(app.buttons["Show Answer"].waitForExistence(timeout: 5))
        attachScreenshot("4-question", app)

        app.buttons["Show Answer"].tap()
        let right = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Right'")).firstMatch
        XCTAssertTrue(right.waitForExistence(timeout: 5))
        attachScreenshot("5-answer", app)

        right.tap()
        XCTAssertTrue(app.buttons["Show Answer"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testTappingReminderOpensQuickReview() throws {
        let app = XCUIApplication()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        launch(app)
        app.buttons["Add Sample Cards"].tap()

        // Grant notification permission the first time this simulator runs the app.
        let turnOn = app.buttons["Turn On Study Notifications"]
        if turnOn.waitForExistence(timeout: 3) {
            turnOn.tap()
            let allow = springboard.alerts.buttons["Allow"]
            if allow.waitForExistence(timeout: 5) { allow.tap() }
        }
        // "Over 2 notifications · next at …", or "Next notification at …" when one is left.
        let today = app.buttons.matching(NSPredicate(format: "label CONTAINS 'next at' OR label CONTAINS 'Next notification at'")).firstMatch
        XCTAssertTrue(today.waitForExistence(timeout: 5))
        attachScreenshot("6-home-with-reminders", app)

        app.buttons["Settings"].tap()
        attachScreenshot("7-settings", app)
        app.buttons["Send a Test Notification"].tap()

        // The test reminder shows the first sample card's question.
        let banner = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS[c] 'process and a thread'")).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 15))
        attachScreenshot("8-banner", springboard)
        banner.tap()

        XCTAssertTrue(app.navigationBars["Quick Review"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["What is the difference between a process and a thread?"].exists)
        attachScreenshot("9-quick-review", app)
    }

    @MainActor
    func testGradingFromReminderRecordsReview() throws {
        let app = XCUIApplication()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        launch(app)
        app.buttons["Add Sample Cards"].tap()
        allowNotificationsIfAsked(app, springboard)

        let studyNow = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Study now'")).firstMatch
        XCTAssertTrue(studyNow.waitForExistence(timeout: 5))
        XCTAssertTrue(studyNow.label.contains("Go through today's cards now"), studyNow.label)

        app.buttons["Settings"].tap()
        app.buttons["Send a Test Notification"].tap()
        app.buttons["Done"].tap()

        let banner = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS[c] 'process and a thread'")).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 15))
        banner.press(forDuration: 1.0)
        // The question comes first, with no answer or grade buttons yet.
        let right = springboard.buttons["Right · in a few hours"]
        let showAnswer = springboard.buttons["Show Answer"]
        XCTAssertTrue(showAnswer.waitForExistence(timeout: 5))
        XCTAssertFalse(right.exists)
        attachScreenshot("09-expanded-reminder-question", springboard)
        showAnswer.tap()
        // The content extension labels each button with where it sends the card next.
        XCTAssertTrue(right.waitForExistence(timeout: 5))
        attachScreenshot("10-expanded-reminder", springboard)
        right.tap()

        // The card moved into learning (a check in a few hours), so it's no longer a new card.
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'OS Fundamentals'")).firstMatch.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Processes'")).firstMatch.tap()
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS 'process and a thread'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        expectation(for: NSPredicate(format: "label CONTAINS 'Due'"), evaluatedWith: card)
        waitForExpectations(timeout: 10)
    }

    @MainActor
    func testRichCardShowsCodeAndImage() throws {
        let app = XCUIApplication()
        launch(app, ["-richCardSample"])
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Study now'")).firstMatch.tap()
        XCTAssertTrue(app.buttons["Show Answer"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["uint64_t cr3 = read_cr3(); // page table root"].exists)
        app.buttons["Show Answer"].tap()
        let image = app.buttons["Image"]
        XCTAssertTrue(image.waitForExistence(timeout: 5))
        app.swipeUp()
        attachScreenshot("13-rich-card", app)
        image.tap()
        XCTAssertTrue(app.buttons["Close Image"].waitForExistence(timeout: 5))
        attachScreenshot("14-zoomed-image", app)
        app.buttons["Close Image"].tap()
        XCTAssertTrue(app.buttons["Image"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testTodayScheduleListsPlannedReminders() throws {
        let app = XCUIApplication()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        launch(app)
        app.buttons["Add Sample Cards"].tap()
        allowNotificationsIfAsked(app, springboard)

        // At least the 7 sample cards: new ones that come back later today count twice.
        XCTAssertNotNil(waitForCardsLeft(app) { $0 >= 7 })
        let today = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Today: '")).firstMatch
        attachScreenshot("15-home-today", app)
        today.tap()
        XCTAssertTrue(app.navigationBars["Today"].waitForExistence(timeout: 5))
        attachScreenshot("16-today-schedule", app)

        // The first upcoming reminder lists its cards and can be studied early. ("1 card" or "3 cards",
        // depending on the simulator's settings.)
        let reminder = app.buttons.matching(NSPredicate(format: "label MATCHES '.*[0-9]+ cards?.*'")).firstMatch
        XCTAssertTrue(reminder.waitForExistence(timeout: 5))
        reminder.tap()
        XCTAssertTrue(app.buttons["Study These Now"].waitForExistence(timeout: 5))
        attachScreenshot("17-reminder-cards", app)
        app.buttons["Study These Now"].tap()
        XCTAssertTrue(app.navigationBars["Quick Review"].waitForExistence(timeout: 5))
    }

    /// Once every ready card is answered, Home doesn't offer Study now, or say there's nothing to study
    /// under a count of cards still to come.
    @MainActor
    func testHomeDoesNotContradictItselfWhenNothingIsReady() throws {
        let app = XCUIApplication()
        launch(app)
        app.buttons["Add Sample Cards"].tap()
        let studyNow = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Study now'")).firstMatch
        XCTAssertTrue(studyNow.waitForExistence(timeout: 5))
        studyNow.tap()
        let show = app.buttons["Show Answer"]
        let right = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Right'")).firstMatch
        while show.waitForExistence(timeout: 2) {
            show.tap()
            XCTAssertTrue(right.waitForExistence(timeout: 5))
            Thread.sleep(forTimeInterval: 0.4)  // Taps right after the answer appears are ignored.
            right.tap()
        }
        XCTAssertTrue(app.staticTexts["Done for now"].waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 0.4)
        app.buttons["Done"].tap()

        // Late in the evening the same-day checks fall on tomorrow, so nothing is left today.
        let today = app.buttons.matching(NSPredicate(format: "label CONTAINS 'later today' OR label CONTAINS 'All done for today'")).firstMatch
        XCTAssertTrue(today.waitForExistence(timeout: 5))
        XCTAssertFalse(studyNow.exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Nothing to study'")).firstMatch.exists)
        attachScreenshot("23-home-nothing-ready", app)
    }

    /// The number in Home's "Today: N cards left" once it meets `condition`, or nil if it doesn't in time.
    @MainActor
    private func waitForCardsLeft(_ app: XCUIApplication, _ condition: (Int) -> Bool) -> Int? {
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Today: '")).firstMatch
        for _ in 0..<20 {
            if row.exists, let count = row.label.split(separator: " ").dropFirst().first.flatMap({ Int($0) }), condition(count) { return count }
            Thread.sleep(forTimeInterval: 0.3)
        }
        return nil
    }

    /// The sample library: OS Fundamentals has 5 cards, ML Foundations 2.
    @MainActor
    func testFocusAndPauseFromALongPress() throws {
        let app = XCUIApplication()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        launch(app)
        app.buttons["Add Sample Cards"].tap()
        allowNotificationsIfAsked(app, springboard)
        let all = try XCTUnwrap(waitForCardsLeft(app) { $0 >= 7 })
        let os = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'OS Fundamentals'")).firstMatch
        let ml = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'ML Foundations'")).firstMatch

        os.press(forDuration: 1.0)
        app.buttons["Focus"].tap()
        XCTAssertNotNil(waitForCardsLeft(app) { $0 >= 5 && $0 < all })
        attachScreenshot("18-focused", app)

        os.press(forDuration: 1.0)
        app.buttons["Stop Focusing"].tap()
        XCTAssertNotNil(waitForCardsLeft(app) { $0 == all })

        ml.press(forDuration: 1.0)
        app.buttons["Pause"].tap()
        XCTAssertNotNil(waitForCardsLeft(app) { $0 >= 5 && $0 < all })
        attachScreenshot("19-paused", app)

        // A paused folder can still be studied on purpose.
        ml.tap()
        let studyNow = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Study now'")).firstMatch
        XCTAssertTrue(studyNow.waitForExistence(timeout: 5))
        XCTAssertTrue(studyNow.label.contains("this folder's cards"), studyNow.label)
        attachScreenshot("20-paused-folder", app)
    }

    @MainActor
    func testSubfolderShowsThePathAboveIt() throws {
        let app = XCUIApplication()
        launch(app)
        app.buttons["Add Sample Cards"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'OS Fundamentals'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["OS Fundamentals"].waitForExistence(timeout: 5))
        attachScreenshot("21-topic", app)
        // A topic has nothing above it.
        XCTAssertFalse(app.descendants(matching: .any)["folderPath"].exists)

        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Memory'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Memory"].waitForExistence(timeout: 5))
        attachScreenshot("22-folder-path", app)

        app.descendants(matching: .any)["folderPath"].buttons["OS Fundamentals"].tap()
        XCTAssertTrue(app.navigationBars["OS Fundamentals"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.navigationBars["Memory"].exists)
    }

    /// The answer buttons appear where Show Answer was, so a double tap must not answer the card unread.
    @MainActor
    func testDoubleTapOnlyRevealsAndUndoBringsACardBack() throws {
        let app = XCUIApplication()
        launch(app)
        app.buttons["Add Sample Cards"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Study now'")).firstMatch.tap()
        let first = app.staticTexts["What is the difference between a process and a thread?"]
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Undo Last Answer"].exists)

        app.buttons["Show Answer"].doubleTap()
        let wrong = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Wrong'")).firstMatch
        XCTAssertTrue(wrong.waitForExistence(timeout: 5))
        XCTAssertTrue(first.exists)
        XCTAssertFalse(app.buttons["Undo Last Answer"].exists)

        wrong.tap()
        XCTAssertTrue(app.buttons["Show Answer"].waitForExistence(timeout: 5))
        XCTAssertTrue(first.waitForNonExistence(timeout: 5))
        attachScreenshot("23-after-answer", app)

        app.buttons["Undo Last Answer"].tap()
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertTrue(wrong.exists)
        XCTAssertFalse(app.buttons["Undo Last Answer"].exists)
        attachScreenshot("24-undone", app)
    }

    @MainActor
    func testNewCardFromHomeGoesInThePickedFolder() throws {
        let app = XCUIApplication()
        launch(app)
        app.buttons["Add Sample Cards"].tap()
        XCTAssertTrue(app.buttons["New Card"].waitForExistence(timeout: 5))
        app.buttons["New Card"].tap()
        let folder = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Folder'")).firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout: 5))
        attachScreenshot("25-new-card-from-home", app)
        folder.tap()
        let memory = app.buttons["OS Fundamentals › Memory"]
        XCTAssertTrue(memory.waitForExistence(timeout: 5))
        attachScreenshot("26-folder-picker", app)
        memory.tap()

        let question = app.textFields.firstMatch
        XCTAssertTrue(question.waitForExistence(timeout: 5))
        question.tap()
        question.typeText("What is {{thrashing}}?")
        app.buttons["Add"].tap()

        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'OS Fundamentals'")).firstMatch.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Memory'")).firstMatch.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'What is […]?'")).firstMatch.waitForExistence(timeout: 5))
        attachScreenshot("27-folder-with-new-card", app)
    }

    @MainActor
    func testSyncScreenShowsPairingSteps() throws {
        let app = XCUIApplication()
        launch(app)
        app.buttons["Settings"].tap()
        attachScreenshot("11-settings-with-sync", app)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Sync with Mac'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Sync with Mac"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Pair"].exists)
        XCTAssertFalse(app.buttons["Pair"].isEnabled)
        attachScreenshot("12-sync-pairing", app)
    }

    private func allowNotificationsIfAsked(_ app: XCUIApplication, _ springboard: XCUIApplication) {
        let turnOn = app.buttons["Turn On Study Notifications"]
        if turnOn.waitForExistence(timeout: 3) {
            turnOn.tap()
            let allow = springboard.alerts.buttons["Allow"]
            if allow.waitForExistence(timeout: 5) { allow.tap() }
        }
    }

    private func attachScreenshot(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
