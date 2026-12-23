import XCTest

/// The App Store screenshots, captured from the running app.
///
/// Launches with `-appStoreScreenshots`, which wipes the app to a fresh install and seeds an adult
/// learner in guided style (see `VocabLoop/App/AppStoreScreenshots.swift`). The test plays one set
/// of twelve items. In that mode every item is a choice question and the right option is named
/// `guided.option.correct`; the others keep `guided.option.<index>`.
///
/// The attachment names are the file names the workflow and the listing uploader expect. They are
/// from the classic card screens; what each one shows now:
///
/// | name | screen |
/// |---|---|
/// | 01-study | item 4: a sentence with the new word highlighted, four meanings |
/// | 02-quiz | item 5: a cloze answered wrongly, with the word's explanation |
/// | 03-goal | the placement result, "从 B1 开始" |
/// | 04-mochi | the set summary, "这一组完成" |
/// | 05-stickers | 进度: vocabulary estimate, level bars, 最近 7 天 |
/// | 06-plus | 麻薯 Plus (iPhone only, the purchase review screenshot) |
///
/// Run by `.github/workflows/screenshots.yml`, which sets `TEST_RUNNER_APPSTORE_SCREENSHOTS=1`
/// (`xcodebuild` hands `TEST_RUNNER_`-prefixed variables to the test runner without the prefix).
/// Everywhere else it skips: it erases the app's data, which the regular suite should not
/// inherit halfway through.
final class AppStoreScreenshotTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["APPSTORE_SCREENSHOTS"] == "1",
            "App Store screenshots run only from the screenshots workflow"
        )
        continueAfterFailure = false
        app = XCUIApplication()
        // Deliberately not `-uiTestingFlipOnly`: that forces the classic flip cards.
        app.launchArguments = [
            "-appStoreScreenshots",
            "-AppleLanguages", "(zh-Hans)",
            "-AppleLocale", "zh_CN",
        ]
        app.launch()
    }

    override func tearDown() {
        app = nil
        super.tearDown()
    }

    func testAppStoreScreenshots() throws {
        // A wiped install imports every word pack before the first set: give it time.
        let start = app.buttons["guided.intro.start"]
        XCTAssertTrue(start.waitForExistence(timeout: 300), "the first set never showed its intro")
        start.tap()

        playSet()

        // The speed round comes before the summary; skipping it records nothing.
        let skip = app.buttons["guided.speed.skip"].firstMatch
        XCTAssertTrue(skip.waitForExistence(timeout: 20), "the set must end with a speed round to skip")
        settle(0.8)
        skip.tap()

        // 04 — the set summary.
        let summary = app.staticTexts["guided.summary.title"]
        XCTAssertTrue(summary.waitForExistence(timeout: 15), "the set did not reach its summary")
        settle(2)
        capture("04-mochi")

        // 进度, in the library.
        let library = app.buttons["打开词库"]
        XCTAssertTrue(library.waitForExistence(timeout: 10))
        library.tap()
        let progressTab = tab("进度")
        XCTAssertTrue(progressTab.waitForExistence(timeout: 10), "the library did not open")
        progressTab.tap()

        // 03 — the placement result, reached through 重新定级 and closed without applying.
        let placement = app.buttons["stats.placement"]
        XCTAssertTrue(placement.waitForExistence(timeout: 20), "进度 has no placement button")
        settle(1)
        placement.tap()
        XCTAssertTrue(app.staticTexts["placement.result"].waitForExistence(timeout: 15), "no placement result")
        settle(2)
        capture("03-goal")
        app.buttons["placement.close"].tap()

        // 05 — the top of 进度.
        XCTAssertTrue(placement.waitForExistence(timeout: 10))
        settle(1.5)
        frameProgressPage()
        settle(2)
        capture("05-stickers")

        // The iPad set is the five store screenshots only; the purchase review screenshot (06)
        // comes from the iPhone run.
        if UIDevice.current.userInterfaceIdiom == .pad { return }

        // 06 — 设置 ▸ 麻薯 Plus, the in-app purchase review screenshot.
        let settingsTab = tab("设置")
        XCTAssertTrue(settingsTab.waitForExistence(timeout: 10))
        settingsTab.tap()
        var plusRow = app.buttons["settings.plus"]
        if !plusRow.waitForExistence(timeout: 10) {
            plusRow = app.staticTexts["麻薯 Plus"].firstMatch
        }
        XCTAssertTrue(plusRow.waitForExistence(timeout: 5), "Settings has no 麻薯 Plus row")
        plusRow.tap()
        XCTAssertTrue(app.staticTexts["plus.title"].waitForExistence(timeout: 10), "the Plus page did not open")
        let buy = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "解锁麻薯 Plus")).firstMatch
        XCTAssertTrue(buy.waitForExistence(timeout: 15), "the Plus page must show its purchase button")
        settle(2)
        capture("06-plus")
    }

    // MARK: - Helpers

    /// The twelve items: all answered correctly except the fifth. Right answers move on by
    /// themselves, so each step waits for its own "第 n 题".
    private func playSet() {
        for number in 1...12 {
            let progress = app.staticTexts
                .matching(NSPredicate(format: "identifier == %@ AND label BEGINSWITH %@", "guided.progress", "第 \(number) 题"))
                .firstMatch
            XCTAssertTrue(progress.waitForExistence(timeout: 20), "item \(number) never appeared")
            // An item ignores taps for its first 0.3 s, and the previous one is still fading.
            settle(1.0)

            let correct = app.buttons["guided.option.correct"].firstMatch
            XCTAssertTrue(correct.waitForExistence(timeout: 10), "item \(number) has no options")

            switch number {
            case 4:
                // 01 — a new word in its sentence, before it is answered.
                XCTAssertTrue(app.staticTexts["这个词在这里的意思是"].exists, "item 4 is not a sentence to guess from")
                capture("01-study")
                correct.tap()
            case 5:
                // 02 — a wrong answer and what it teaches.
                XCTAssertTrue(app.staticTexts["选出空缺的词"].exists, "item 5 is not a cloze")
                wrongOption().tap()
                let next = app.buttons["guided.continue"]
                XCTAssertTrue(next.waitForExistence(timeout: 10), "a wrong answer must wait for 继续")
                settle(2.5)
                capture("02-quiz")
                next.tap()
            default:
                correct.tap()
            }
        }
    }

    /// Any option but the right one (which is not named by its index).
    private func wrongOption() -> XCUIElement {
        for index in 0..<4 {
            let option = app.buttons["guided.option.\(index)"]
            if option.exists { return option }
        }
        XCTFail("no wrong option on screen")
        return app.buttons["guided.option.0"]
    }

    /// A tab of the library: in the tab bar on iPhone, in the top bar on iPad.
    private func tab(_ title: String) -> XCUIElement {
        let inBar = app.tabBars.buttons[title]
        if inBar.waitForExistence(timeout: 5) { return inBar }
        return app.buttons[title].firstMatch
    }

    /// Scroll 进度 just far enough that 最近 7 天 is on screen, keeping the estimate's top.
    private func frameProgressPage() {
        let estimate = app.descendants(matching: .any).matching(identifier: "stats.estimate").firstMatch
        let weekLink = app.buttons["本周详情"].firstMatch
        guard estimate.exists, weekLink.exists else { return }
        let window = app.windows.firstMatch
        let height: CGFloat = window.frame.height
        let overflow: CGFloat = weekLink.frame.maxY - height * 0.88
        let headroom: CGFloat = estimate.frame.minY - height * 0.14
        let distance: CGFloat = min(overflow, headroom)
        guard distance > 0 else { return }
        let from = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
        // About 10 points of a drag go into recognising it.
        let to = from.withOffset(CGVector(dx: 0, dy: -(distance + 10)))
        from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.3)
    }

    /// Let animations, toasts and sheet transitions finish before a capture.
    private func settle(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }

    /// The whole screen, status bar included, kept even though the test passes.
    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
