import XCTest

/// Plays a first run in guided style — placement, one whole set, the summary — and attaches a
/// screenshot at every step, for visual review of screens no other test opens.
///
/// Run by `.github/workflows/preview.yml`, which sets `TEST_RUNNER_GUIDED_PREVIEW=1`. Skipped in
/// the ordinary suite: it answers at random, so it asserts only that the set can be finished.
final class GuidedWalkthroughTests: XCTestCase {
    private var app: XCUIApplication!
    private var shotCount = 0
    private var otherShotCount = 0
    private var beginnerShotCount = 0

    override func setUpWithError() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["GUIDED_PREVIEW"] == "1",
            "guided walkthrough runs only from the preview workflow"
        )
        continueAfterFailure = true
        app = XCUIApplication()
        app.launchArguments = [
            "-uiTestingResetFirstRun",
            "-AppleLanguages", "(zh-Hans)",
            "-AppleLocale", "zh_CN",
        ]
        app.launch()
    }

    func testWalkThroughAFirstGuidedSet() throws {
        let deadline = Date().addingTimeInterval(420)
        var lastStep = ""
        var placementAnswers = 0
        var reachedSummary = false

        while Date() < deadline {
            let step = act(placementAnswers: &placementAnswers)
            if step == "summary" {
                reachedSummary = true
                break
            }
            if step.isEmpty {
                _ = app.buttons["guided.continue"].waitForExistence(timeout: 0.7)
            } else if step != lastStep || step == "option" {
                lastStep = step
            }
        }
        XCTAssertTrue(reachedSummary, "a first guided set must reach its summary")
        shot("summary")

        // The pages behind the set.
        let library: XCUIElement = app.buttons["打开词库"]
        if library.waitForExistence(timeout: 5) {
            library.tap()
            let tabBar: XCUIElement = app.tabBars.firstMatch
            if tabBar.waitForExistence(timeout: 10) {
                shot("today")
                for label in ["进度", "设置"] {
                    let tab: XCUIElement = tabBar.buttons[label]
                    if tab.exists {
                        tab.tap()
                        shot(label == "进度" ? "progress" : "settings")
                        app.swipeUp()
                        shot(label == "进度" ? "progress-2" : "settings-2")
                        if label == "进度" {
                            app.swipeUp()
                            shot("progress-3")
                        }
                    }
                }
            }
        }
    }

    // MARK: - The other screens

    /// Screens the first run never reaches, named `hNN-*`. A separate method, so a failure here
    /// keeps the first run's screenshots. Nothing is asserted: a screen that cannot be reached is
    /// recorded as `hNN-missing-<what>` and the walk goes on.
    func testWalkThroughTheOtherScreens() throws {
        let locale: [String] = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.terminate()
        app.launchArguments = ["-uiTestingRichFormats", "-uiTestingPlus"] + locale
        app.launch()

        playARichSet()
        restAndTakeTheNextSet()
        visitTheLibrary()

        // The Plus page is seen by someone without Plus, and without the wipe.
        app.terminate()
        app.launchArguments = locale
        app.launch()
        photographThePlusPage()
    }

    // MARK: - The beginner track

    /// A first run in Thai by someone who knows none of it, named `tNN-*`: the two-way placement
    /// screen, a 认识卡, a listening question with Chinese options, a choice with romanization and
    /// the summary. Nothing is asserted; what cannot be reached is `tNN-missing-<what>`.
    func testWalkThroughTheBeginnerTrack() throws {
        app.terminate()
        app.launchArguments = [
            "-uiTestingFreshOnboarding",
            "-AppleLanguages", "(zh-Hans)",
            "-AppleLocale", "zh_CN",
        ]
        app.launch()

        var taken: Set<String> = []
        if startThaiFromZero(taken: &taken) {
            playABeginnerSet(taken: &taken)
            photographTheBeginnerSetting(taken: &taken)
        }
        for what in ["placement-choice", "placement-item", "introduce", "listen", "choice", "summary", "settings"]
        where !taken.contains(what) {
            beginnerShot("missing-\(what)")
        }
    }

    /// Onboarding with 泰语, a look at one placement word, then "零基础，从头学".
    private func startThaiFromZero(taken: inout Set<String>) -> Bool {
        let thai: XCUIElement = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '泰语'")).firstMatch
        // The account page comes first when it was not already dismissed.
        if !thai.waitForExistence(timeout: 60) { _ = tap("不注册，直接使用") }
        guard thai.waitForExistence(timeout: 30) else { return false }
        thai.tap()
        guard tap("继续") else { return false }
        let start: XCUIElement = app.buttons["onboarding.placement.start"]
        guard start.waitForExistence(timeout: 10) else { return false }
        Thread.sleep(forTimeInterval: 0.6)
        start.tap()
        // The Thai packs are imported first.
        let zero: XCUIElement = app.buttons["placement.zero"]
        guard zero.waitForExistence(timeout: 180) else { return false }
        beginnerShot("placement-choice")
        taken.insert("placement-choice")

        if tap("placement.quiz"), app.buttons["placement.option.0"].waitForExistence(timeout: 30) {
            beginnerShot("placement-item")
            taken.insert("placement-item")
            _ = tap("placement.close")
            guard start.waitForExistence(timeout: 10) else { return false }
            start.tap()
            guard zero.waitForExistence(timeout: 30) else { return false }
        }
        zero.tap()
        return app.buttons["guided.intro.start"].waitForExistence(timeout: 120)
    }

    private func playABeginnerSet(taken: inout Set<String>) {
        let deadline = Date().addingTimeInterval(300)
        while Date() < deadline {
            if app.buttons["guided.summary.next"].exists {
                Thread.sleep(forTimeInterval: 1.0)
                beginnerShot("summary")
                taken.insert("summary")
                return
            }
            if tap("guided.intro.start") || tap("guided.continue") { continue }
            let introduced: XCUIElement = app.buttons["guided.introduce.next"]
            if introduced.exists, introduced.isHittable {
                if !taken.contains("introduce") {
                    beginnerShot("introduce")
                    taken.insert("introduce")
                }
                // The button ignores taps for the first moment.
                Thread.sleep(forTimeInterval: 0.5)
                introduced.tap()
                continue
            }
            let option: XCUIElement = app.buttons["guided.option.1"]
            if option.exists, option.isHittable {
                let what = app.buttons["guided.listen"].exists ? "listen" : "choice"
                Thread.sleep(forTimeInterval: 0.5)
                if !taken.contains(what) {
                    beginnerShot(what)
                    taken.insert(what)
                }
                option.tap()
                Thread.sleep(forTimeInterval: 1.2)
                continue
            }
            _ = app.buttons["guided.introduce.next"].waitForExistence(timeout: 0.7)
        }
    }

    /// 设置 ▸ 每一组 ▸ 入门模式.
    private func photographTheBeginnerSetting(taken: inout Set<String>) {
        guard openLibrary() else { return }
        app.tabBars.firstMatch.buttons["设置"].tap()
        let toggle: XCUIElement = app.switches["settings.beginner"]
        guard scroll(to: toggle) else { return }
        beginnerShot("settings")
        taken.insert("settings")
    }

    private func beginnerShot(_ name: String) {
        guard beginnerShotCount < 30 else { return }
        beginnerShotCount += 1
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = String(format: "t%02d-%@", beginnerShotCount, name)
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// One set with typed and sentence questions, then its speed round, to the summary.
    private func playARichSet() {
        // A wiped install imports every word again before the first set.
        _ = app.buttons["guided.intro.start"].waitForExistence(timeout: 120)
        let deadline = Date().addingTimeInterval(420)
        var taken: Set<String> = []

        while Date() < deadline {
            if app.buttons["guided.summary.next"].exists { break }
            if tap("guided.intro.start") { continue }
            if app.buttons["guided.speed.start"].exists, app.buttons["guided.speed.start"].isHittable {
                otherShot("speed-ready")
                taken.insert("speed-ready")
                app.buttons["guided.speed.start"].tap()
                playTheSpeedRound(taken: &taken)
                continue
            }
            if tap("guided.continue") { continue }
            let field: XCUIElement = app.textFields["guided.typedField"]
            if field.exists, field.isHittable {
                answerTyped(field, taken: &taken)
                continue
            }
            if app.buttons["guided.tiles.submit"].exists, app.buttons["guided.tiles.submit"].isHittable {
                if !taken.contains("tiles-placed") {
                    otherShot("tiles-placed")
                    taken.insert("tiles-placed")
                }
                app.buttons["guided.tiles.submit"].tap()
                Thread.sleep(forTimeInterval: 1.2)
                continue
            }
            let tiles: [XCUIElement] = app.buttons.matching(
                NSPredicate(format: "identifier BEGINSWITH 'guided.tile.'")
            ).allElementsBoundByIndex
            if let tile = tiles.last, tile.exists, tile.isHittable {
                tile.tap()
                continue
            }
            let option: XCUIElement = app.buttons["guided.option.1"]
            if option.exists, option.isHittable {
                option.tap()
                Thread.sleep(forTimeInterval: 1.2)
                continue
            }
            if tap("guided.flip.remembered") || tap("guided.flip.reveal") { continue }
            _ = app.buttons["guided.continue"].waitForExistence(timeout: 0.7)
        }

        for what in ["typed-hint", "typed-near-miss", "tiles-placed", "speed-ready", "speed-running", "speed-time-up"]
        where !taken.contains(what) {
            otherShot("missing-\(what)")
        }
    }

    /// The first typed question uses a hint; a later one, long enough, is typed one letter off.
    private func answerTyped(_ field: XCUIElement, taken: inout Set<String>) {
        let debug: XCUIElement = app.descendants(matching: .any).matching(identifier: "guided.debug.answer").firstMatch
        let answer: String = debug.waitForExistence(timeout: 3) ? debug.label : ""
        guard !answer.isEmpty else {
            _ = tap("guided.dontKnow")
            return
        }
        var text: String = answer
        var isNearMiss = false
        if !taken.contains("typed-hint") {
            otherShot("typed")
            if tap("guided.hint") {
                otherShot("typed-hint")
                taken.insert("typed-hint")
            }
        } else if !taken.contains("typed-near-miss"), answer.count >= 5 {
            text = String(answer.dropLast()) + (answer.hasSuffix("x") ? "z" : "x")
            isNearMiss = true
        }
        field.tap()
        // A fresh simulator covers the keyboard with a tip the first time it comes up.
        let tip: XCUIElement = app.buttons["Continue"]
        if tip.waitForExistence(timeout: 2) { tip.tap() }
        // Return submits.
        field.typeText(text + "\n")
        if isNearMiss, app.buttons["guided.continue"].waitForExistence(timeout: 5) {
            otherShot("typed-near-miss")
            taken.insert("typed-near-miss")
        } else {
            Thread.sleep(forTimeInterval: 1.2)
        }
    }

    private func playTheSpeedRound(taken: inout Set<String>) {
        let yes: XCUIElement = app.buttons["guided.speed.yes"]
        guard yes.waitForExistence(timeout: 5) else { return }
        // The buttons ignore taps for the first moment.
        Thread.sleep(forTimeInterval: 0.6)
        otherShot("speed-running")
        taken.insert("speed-running")
        // Both answers, so that ✓ and ✗ are each likely to be seen.
        for identifier in ["guided.speed.yes", "guided.speed.no", "guided.speed.yes"] {
            if tap(identifier) { otherShot("speed-flash") }
        }
        if app.staticTexts["guided.speed.timeUp"].waitForExistence(timeout: 60) {
            otherShot("speed-time-up")
            taken.insert("speed-time-up")
        }
        _ = app.buttons["guided.summary.next"].waitForExistence(timeout: 15)
    }

    /// The summary, the rest screen, 今天 with its 再来一组, and the set that one tap starts.
    private func restAndTakeTheNextSet() {
        let done: XCUIElement = app.buttons["guided.summary.done"]
        guard done.waitForExistence(timeout: 10) else {
            otherShot("missing-summary")
            return
        }
        // The summary's buttons wait a moment before taking taps.
        Thread.sleep(forTimeInterval: 1.0)
        otherShot("summary")
        done.tap()
        if app.buttons["guided.rest.next"].waitForExistence(timeout: 5) {
            otherShot("rest")
        } else {
            otherShot("missing-rest")
        }
        guard openLibrary() else { return }
        let next: XCUIElement = app.buttons["home.startSet"]
        guard next.waitForExistence(timeout: 10) else {
            otherShot("missing-today")
            return
        }
        otherShot("today-after-a-set")
        next.tap()
        if app.staticTexts["guided.progress"].waitForExistence(timeout: 15) {
            otherShot("next-set")
        } else {
            otherShot("missing-next-set")
        }
    }

    /// 设置 ▸ 学习主题, the day-7 report and the weekly recap.
    private func visitTheLibrary() {
        guard openLibrary() else { return }
        let tabBar: XCUIElement = app.tabBars.firstMatch

        tabBar.buttons["设置"].tap()
        let topic: XCUIElement = app.buttons["settings.topic"]
        if scroll(to: topic) {
            topic.tap()
            Thread.sleep(forTimeInterval: 1.0)
            otherShot("topic-picker")
            goBack()
        } else {
            otherShot("missing-topic-picker")
        }

        tabBar.buttons["进度"].tap()
        let report: XCUIElement = app.buttons["stats.report.7"]
        if scroll(to: report) {
            report.tap()
            Thread.sleep(forTimeInterval: 1.0)
            otherShot("report")
            app.swipeUp()
            otherShot("report-2")
            goBack()
        } else {
            otherShot("missing-report")
        }

        let recap: XCUIElement = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '本周详情'")).firstMatch
        if scroll(to: recap) {
            recap.tap()
            Thread.sleep(forTimeInterval: 1.0)
            otherShot("weekly-recap")
            app.swipeUp()
            otherShot("weekly-recap-2")
        } else {
            otherShot("missing-weekly-recap")
        }
    }

    private func photographThePlusPage() {
        _ = app.buttons["打开词库"].waitForExistence(timeout: 60)
        guard openLibrary() else { return }
        app.tabBars.firstMatch.buttons["设置"].tap()
        let plus: XCUIElement = app.buttons["settings.plus"]
        guard scroll(to: plus) else {
            otherShot("missing-plus")
            return
        }
        plus.tap()
        Thread.sleep(forTimeInterval: 1.5)
        otherShot("plus")
        app.swipeUp()
        otherShot("plus-2")
    }

    private func openLibrary() -> Bool {
        // Still open when an earlier step could not leave it.
        if app.tabBars.firstMatch.exists { return true }
        let library: XCUIElement = app.buttons["打开词库"]
        guard library.waitForExistence(timeout: 10), library.isHittable else {
            otherShot("missing-library")
            return false
        }
        library.tap()
        guard app.tabBars.firstMatch.waitForExistence(timeout: 10) else {
            otherShot("missing-library")
            return false
        }
        return true
    }

    private func goBack() {
        let back: XCUIElement = app.navigationBars.buttons.element(boundBy: 0)
        if back.exists, back.isHittable { back.tap() }
    }

    /// Swipe up until `element` can be tapped.
    private func scroll(to element: XCUIElement) -> Bool {
        _ = element.waitForExistence(timeout: 3)
        for _ in 0..<6 {
            if element.exists, element.isHittable { return true }
            app.swipeUp()
        }
        return element.exists && element.isHittable
    }

    private func tap(_ identifier: String) -> Bool {
        let button: XCUIElement = app.buttons[identifier]
        guard button.exists, button.isHittable else { return false }
        button.tap()
        return true
    }

    private func otherShot(_ name: String) {
        guard otherShotCount < 70 else { return }
        otherShotCount += 1
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = String(format: "h%02d-%@", otherShotCount, name)
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Do the one thing the current screen wants, and say what it was.
    private func act(placementAnswers: inout Int) -> String {
        if app.staticTexts["guided.summary.title"].exists || app.buttons["guided.summary.next"].exists {
            return "summary"
        }
        if tapIfHittable("onboarding.placement.start", shotName: "onboarding-placement") { return "placement-start" }
        if app.buttons["placement.apply"].exists {
            shot("placement-result")
            app.buttons["placement.apply"].tap()
            return "placement-apply"
        }
        if app.buttons["placement.option.0"].exists, app.buttons["placement.option.0"].isHittable {
            if placementAnswers < 2 { shot("placement-item") }
            placementAnswers += 1
            // Mostly right-looking taps with some "不认识", so the staircase moves.
            if placementAnswers % 3 == 0, app.buttons["placement.dontKnow"].exists {
                app.buttons["placement.dontKnow"].tap()
            } else {
                app.buttons["placement.option.\(placementAnswers % 4)"].tap()
            }
            return "placement"
        }
        if tapIfHittable("guided.intro.start", shotName: "intro") { return "intro" }
        if tapIfHittable("guided.continue", shotName: "feedback") { return "continue" }
        if tapIfHittable("guided.speed.start", shotName: "speed-ready") { return "speed-start" }
        if app.buttons["guided.speed.yes"].exists, app.buttons["guided.speed.yes"].isHittable {
            if Int.random(in: 0..<6) == 0 { shot("speed") }
            let yes: XCUIElement = app.buttons["guided.speed.yes"]
            if yes.exists, yes.isHittable { yes.tap() }
            return "speed"
        }
        if tapIfHittable("guided.flip.remembered", shotName: "flip-back") { return "flip-grade" }
        if tapIfHittable("guided.flip.reveal", shotName: "flip") { return "flip" }
        let option: XCUIElement = app.buttons["guided.option.1"]
        if option.exists, option.isHittable {
            shot("item")
            option.tap()
            // Catch the right-answer state before it moves on.
            shot("answered")
            // A right answer moves on by itself after 0.8 s; let it, so the next look at the
            // screen sees one item and not the handover between two.
            Thread.sleep(forTimeInterval: 1.2)
            return "option"
        }
        if tapIfHittable("guided.tiles.submit", shotName: "tiles-ready") { return "tiles-submit" }
        // Placed tiles carry another identifier, so every match is one still to be placed.
        let tiles: [XCUIElement] = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'guided.tile.'")
        ).allElementsBoundByIndex
        if let tile = tiles.last, tile.exists, tile.isHittable {
            shot("tiles")
            tile.tap()
            return "tile"
        }
        if app.textFields["guided.typedField"].exists {
            shot("typed")
            if app.buttons["guided.hint"].exists, app.buttons["guided.hint"].isHittable {
                app.buttons["guided.hint"].tap()
                shot("typed-hint")
            }
            if app.buttons["guided.dontKnow"].exists { app.buttons["guided.dontKnow"].tap() }
            return "typed"
        }
        // First-run screens before placement.
        for label in ["不注册，直接使用", "开始学习", "继续"] {
            let button: XCUIElement = app.buttons[label]
            if button.exists, button.isHittable {
                shot("first-run")
                button.tap()
                return "first-run"
            }
        }
        return ""
    }

    private func tapIfHittable(_ identifier: String, shotName: String) -> Bool {
        let button: XCUIElement = app.buttons[identifier]
        guard button.exists, button.isHittable else { return false }
        shot(shotName)
        button.tap()
        return true
    }

    private func shot(_ name: String) {
        guard shotCount < 70 else { return }
        shotCount += 1
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = String(format: "g%02d-%@", shotCount, name)
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
