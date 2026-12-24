import XCTest
@testable import VocabLoop

/// The formatting rules behind the guided screens, placement and 进度 (docs/STUDY-LOOP-1.1.md §6).
@MainActor
final class GuidedDisplayTests: XCTestCase {
    func testPercentRoundsAndClamps() {
        XCTAssertEqual(GuidedDisplay.percent(0.834), "83%")
        XCTAssertEqual(GuidedDisplay.percent(0.836), "84%")
        XCTAssertEqual(GuidedDisplay.percent(1.2), "100%")
        XCTAssertEqual(GuidedDisplay.percent(-0.1), "0%")
    }

    func testSignedUsesARealMinusAndShowsZeroAsGain() {
        XCTAssertEqual(GuidedDisplay.signed(12), "+12")
        XCTAssertEqual(GuidedDisplay.signed(0), "+0")
        XCTAssertEqual(GuidedDisplay.signed(-3), "−3")
    }

    func testTallyShowsTheCountsBehindAPercentage() {
        XCTAssertEqual(GuidedDisplay.tally(correct: 9, answered: 12), "9/12")
        XCTAssertNil(GuidedDisplay.tally(correct: 0, answered: 0))
    }

    func testEveryFormatHasANameAndAPlaceInTheReport() {
        for kind in QuestionKind.allCases {
            XCTAssertFalse(GuidedDisplay.formatName(kind).isEmpty, "\(kind)")
            XCTAssertTrue(GuidedDisplay.reportFormatOrder.contains(kind), "\(kind) missing from the report")
        }
        XCTAssertEqual(Set(GuidedDisplay.reportFormatOrder).count, GuidedDisplay.reportFormatOrder.count)
    }

    func testTopicNamesFallBackToTheTag() {
        XCTAssertEqual(GuidedDisplay.topicName("business"), "职场商务")
        XCTAssertEqual(GuidedDisplay.topicName("finance"), "金融理财")
        XCTAssertEqual(GuidedDisplay.topicName("astronomy"), "astronomy")
    }

    func testPlacementProgressStartsEmptyAndNeverOverflows() {
        XCTAssertEqual(GuidedDisplay.placementProgress(itemNumber: 1, maxItems: 24), 0)
        XCTAssertEqual(GuidedDisplay.placementProgress(itemNumber: 13, maxItems: 24), 0.5, accuracy: 0.0001)
        XCTAssertEqual(GuidedDisplay.placementProgress(itemNumber: 40, maxItems: 24), 1)
        XCTAssertEqual(GuidedDisplay.placementProgress(itemNumber: 3, maxItems: 0), 0)
    }

    func testSpeedRoundClock() {
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        let endsAt = start.addingTimeInterval(45)
        XCTAssertEqual(GuidedDisplay.remainingFraction(endsAt: endsAt, now: start, duration: 45), 1)
        XCTAssertEqual(
            GuidedDisplay.remainingFraction(endsAt: endsAt, now: start.addingTimeInterval(9), duration: 45),
            0.8, accuracy: 0.0001
        )
        XCTAssertEqual(GuidedDisplay.remainingFraction(endsAt: endsAt, now: endsAt.addingTimeInterval(5), duration: 45), 0)
        XCTAssertEqual(GuidedDisplay.secondsLeft(endsAt: endsAt, now: start), 45)
        XCTAssertEqual(GuidedDisplay.secondsLeft(endsAt: endsAt, now: start.addingTimeInterval(44.2)), 1)
        XCTAssertEqual(GuidedDisplay.secondsLeft(endsAt: endsAt, now: endsAt.addingTimeInterval(1)), 0)
    }

    func testChangeTodayIsZeroWithoutASetToday() {
        XCTAssertEqual(GuidedDisplay.changeToday(estimate: 2_340, estimateAtDayStart: nil), 0)
        XCTAssertEqual(GuidedDisplay.changeToday(estimate: 2_340, estimateAtDayStart: 2_328), 12)
    }

    func testPlacementExplanationNamesTheKnownBands() {
        XCTAssertEqual(GuidedDisplay.placementHeadline(floor: .b1), "从 B1 开始")
        XCTAssertEqual(
            GuidedDisplay.placementExplanation(floor: .a1, ceiling: .a2, knownBands: []),
            "新词从 A1–A2 里选。"
        )
        let text = GuidedDisplay.placementExplanation(floor: .b1, ceiling: .b2, knownBands: [.a1, .a2])
        XCTAssertTrue(text.hasPrefix("新词从 B1–B2 里选。"), text)
        XCTAssertTrue(text.contains("A1、A2"), text)
        XCTAssertEqual(
            GuidedDisplay.placementExplanation(floor: .c1, ceiling: .c1, knownBands: []),
            "新词从 C1 里选。"
        )
    }

    func testHomeStatusFollowsTheSet() {
        let fallback = GuidedSetStatus.make(stage: nil, introLine: "", itemNumber: 0, itemCount: 0, setSize: 12)
        XCTAssertEqual(fallback.actionTitle, "开始一组")
        XCTAssertTrue(fallback.line.hasPrefix("每组 12 题 · 约 "), fallback.line)

        let intro = GuidedSetStatus.make(
            stage: .intro, introLine: "这一组 12 题 · 约 4 分钟", itemNumber: 1, itemCount: 12, setSize: 12
        )
        XCTAssertEqual(intro.line, "这一组 12 题 · 约 4 分钟")

        let midway = GuidedSetStatus.make(stage: .item, introLine: "", itemNumber: 7, itemCount: 12, setSize: 12)
        XCTAssertEqual(midway.line, "这一组做到第 7 / 12 题")
        XCTAssertEqual(midway.actionTitle, "继续这一组")

        let nothing = GuidedSetStatus.make(stage: .nothingToStudy, introLine: "", itemNumber: 0, itemCount: 0, setSize: 8)
        XCTAssertEqual(nothing.actionTitle, "开始一组")
    }

    func testTodayOffersTheNextSetOnceOneIsFinished() {
        func status(_ stage: GuidedSetSession.Stage?) -> GuidedSetStatus {
            GuidedSetStatus.make(stage: stage, introLine: "", itemNumber: 2, itemCount: 12, setSize: 12)
        }
        XCTAssertEqual(status(.summary).buttonTitle(setsToday: 1), "再来一组")
        XCTAssertTrue(status(.summary).startsNextSet(setsToday: 1))
        XCTAssertEqual(status(.intro).buttonTitle(setsToday: 2), "再来一组", "a relaunch after a set")
        XCTAssertEqual(status(.intro).buttonTitle(setsToday: 0), "开始这一组")
        XCTAssertEqual(status(.summary).buttonTitle(setsToday: 0), "回到学习")
        for stage in [GuidedSetSession.Stage.item, .speedRound] {
            XCTAssertEqual(status(stage).buttonTitle(setsToday: 1), "继续这一组")
            XCTAssertFalse(status(stage).startsNextSet(setsToday: 1))
        }
    }

    @MainActor
    func testTheNextSetRequestIsTakenOnce() {
        let request = NextSetRequest()
        XCTAssertFalse(request.take())
        request.isPending = true
        XCTAssertTrue(request.take())
        XCTAssertFalse(request.take())
    }

    private func summary(estimate: Int, change: Int, learning: Int) -> SetSummary {
        SetSummary(
            itemCount: 12, newWords: 0, wordsMarkedKnown: 0, correctCount: 0, answeredCount: 0,
            durationSeconds: 60, speedScore: nil, speedBest: nil, isNewSpeedBest: false,
            vocabularyEstimate: estimate, vocabularyChangeToday: change, wordsInLearning: learning,
            currentBand: nil, isFirstSetToday: true, streak: 1
        )
    }

    func testAZeroIsReplacedByTheWordsInLearning() {
        XCTAssertEqual(GuidedCopy.estimateLine(summary(estimate: 40, change: 3, learning: 4)), "词汇量估计 40（今天 +3）")
        XCTAssertEqual(GuidedCopy.estimateLine(summary(estimate: 40, change: 0, learning: 4)), "词汇量估计 40（4 个词学习中）")
        XCTAssertEqual(GuidedCopy.estimateLine(summary(estimate: 40, change: 0, learning: 0)), "词汇量估计 40")
        XCTAssertEqual(GuidedCopy.estimateLine(summary(estimate: 0, change: 0, learning: 6)), "6 个词学习中")
        XCTAssertNil(summary(estimate: 0, change: 0, learning: 6).accuracy)
    }

    func testSpokenResultsAndTheEndOfTheClock() {
        XCTAssertEqual(GuidedCopy.announcement(isCorrect: true, wasNearMiss: false, answer: "apple"), "答对")
        XCTAssertEqual(GuidedCopy.announcement(isCorrect: false, wasNearMiss: false, answer: "apple"), "答错，正确答案是 apple")
        XCTAssertEqual(GuidedCopy.announcement(isCorrect: true, wasNearMiss: true, answer: "apple"), "答对，拼写接近，正确拼写是 apple")
        XCTAssertEqual(GuidedCopy.timeUpLine(score: 12), "时间到 · 得分 12")
    }

    func testGuidedStyleHidesTheRewardChromeOutsideASet() {
        XCTAssertTrue(StudySessionView.hidesRewardChrome(style: .guided, phase: .reviewing))
        XCTAssertTrue(StudySessionView.hidesRewardChrome(style: .guided, phase: .finished))
        XCTAssertFalse(StudySessionView.hidesRewardChrome(style: .guided, phase: .guided), "a set draws its own chrome")
        XCTAssertFalse(StudySessionView.hidesRewardChrome(style: .classic, phase: .reviewing))
    }

    /// The adult tone, checked where it is cheapest to check: no exclamation marks and no 啦 / 哦
    /// in the copy these helpers produce.
    func testCopyIsPlain() {
        var samples = [
            GuidedDisplay.placementExplanation(floor: .b1, ceiling: .b2, knownBands: [.a1, .a2]),
            GuidedDisplay.topicCounts(remaining: 0, total: 40),
            GuidedDisplay.topicCounts(remaining: 3, total: 40),
        ]
        for stage in [GuidedSetSession.Stage.intro, .item, .speedRound, .summary] {
            let status = GuidedSetStatus.make(stage: stage, introLine: "", itemNumber: 2, itemCount: 12, setSize: 12)
            samples += [status.line, status.actionTitle]
        }
        samples += PlusView.freeItems
        for text in samples {
            XCTAssertFalse(text.contains("!") || text.contains("！"), text)
            XCTAssertFalse(text.contains("啦") || text.contains("哦"), text)
        }
    }
}
