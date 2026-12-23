import XCTest

/// Plays a first run in guided style — placement, one whole set, the summary — and attaches a
/// screenshot at every step, for visual review of screens no other test opens.
///
/// Run by `.github/workflows/preview.yml`, which sets `TEST_RUNNER_GUIDED_PREVIEW=1`. Skipped in
/// the ordinary suite: it answers at random, so it asserts only that the set can be finished.
final class GuidedWalkthroughTests: XCTestCase {
    private var app: XCUIApplication!
    private var shotCount = 0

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
        // Placed tiles come first on screen, so the last match is one still to be placed.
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
