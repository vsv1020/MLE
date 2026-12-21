import XCTest
import SwiftData
@testable import VocabLoop

/// A guided set end to end on the real object graph (docs/STUDY-LOOP-1.1.md §4, §5).
@MainActor
final class GuidedSetSessionTests: XCTestCase {
    private var dependencies: AppDependencies!

    override func setUpWithError() throws {
        try super.setUpWithError()
        dependencies = try StudyLoopFixtures.makeDependencies()
        // Thirty bundled-looking words, none enrolled: a fresh install.
        try StudyLoopFixtures.makeWords(in: dependencies.context, prefix: "word", count: 30)
    }

    override func tearDown() {
        dependencies = nil
        super.tearDown()
    }

    /// Answer whatever is on screen correctly, and move on.
    private func answerRight(_ session: GuidedSetSession, at now: Date) throws {
        let question = try XCTUnwrap(session.currentQuestion)
        switch question.kind {
        case .multipleChoice, .listenChoose, .clozeChoose, .contextGuess:
            session.choose(optionIndex: question.correctIndex, now: now)
        case .typed:
            session.submitTyped(question.answerText, now: now)
        case .sentenceBuild:
            for tile in question.tiles.sorted(by: { $0.id < $1.id }) { session.placeTile(id: tile.id, now: now) }
        case .flip:
            session.selfGrade(remembered: true, now: now)
        }
        XCTAssertEqual(session.feedback?.isCorrect, true, "\(question.kind)")
        session.advance(now: now)
    }

    func testAFreshInstallGetsAShortSetOfNewWordsAskedInContext() throws {
        let session = GuidedSetSession(dependencies: dependencies)
        session.start(now: referenceDate)

        XCTAssertEqual(session.stage, .intro)
        XCTAssertEqual(session.itemCount, 8, "four new words, twice each, nothing else to fill with")
        XCTAssertEqual(session.introLine, "这一组 8 题 · 约 3 分钟")
        XCTAssertTrue(session.introRequiresTap, "the first set of the day waits for a tap")

        session.beginItems(now: referenceDate)
        XCTAssertEqual(session.stage, .item)
        XCTAssertEqual(session.currentQuestion?.kind, .contextGuess)
        XCTAssertTrue(session.canMarkKnown)
        XCTAssertTrue(session.isNewWord)
    }

    func testFinishingASetCountsTheDayAndRecordsProgress() throws {
        let session = GuidedSetSession(dependencies: dependencies)
        session.start(now: referenceDate)
        session.beginItems(now: referenceDate)
        var now = referenceDate
        var previous: QuestionKind?
        var guardCount = 0
        while session.stage == .item, guardCount < 40 {
            let kind = try XCTUnwrap(session.currentQuestion?.kind)
            if let previous, kind == previous, kind != .contextGuess {
                XCTFail("\(kind) twice in a row")
            }
            previous = kind
            now = now.addingTimeInterval(2)
            try answerRight(session, at: now)
            guardCount += 1
        }
        XCTAssertEqual(session.stage, .summary, "fewer than eight learned words: no speed round")
        let summary = try XCTUnwrap(session.summary)
        XCTAssertEqual(summary.newWords, 4)
        XCTAssertEqual(summary.answeredCount, 8)
        XCTAssertEqual(summary.accuracy, 1)
        XCTAssertTrue(summary.isFirstSetToday)
        XCTAssertNil(summary.speedScore)
        XCTAssertEqual(summary.vocabularyEstimate, 4, "two right answers in a row graduate a new word")
        XCTAssertEqual(summary.vocabularyChangeToday, 4)
        XCTAssertEqual(GuidedCopy.summaryLine(summary), "新学 4 个词 · 正确率 100% · 用时 16 秒")

        let preferences = try XCTUnwrap(dependencies.preferences)
        let day = try XCTUnwrap(try dependencies.review.studyDay(for: now, preferences: preferences, createIfMissing: false))
        XCTAssertEqual(day.setsCompleted, 1)
        XCTAssertEqual(day.setReviewsCompleted, 8)
        XCTAssertTrue(day.countsForStreak)
        XCTAssertTrue(day.goalMet, "in guided style the goal is one set")
        XCTAssertEqual(try dependencies.engagement.streak(preferences: preferences, now: now).current, 1)

        let snapshot = try XCTUnwrap(try dependencies.progress.snapshots(languageCode: "en").last)
        XCTAssertEqual(snapshot.setsCompleted, 1)
        XCTAssertEqual(snapshot.formatAnswered[QuestionKind.contextGuess.rawValue], 4)
        XCTAssertEqual(try dependencies.placement.profile(languageCode: "en").firstSetDayKey, snapshot.dayKey)

        // The next set of the day goes straight in.
        session.startNextSet(now: now)
        XCTAssertFalse(session.introRequiresTap)
    }

    func testAnAbandonedSetDoesNotKeepTheStreak() throws {
        let session = GuidedSetSession(dependencies: dependencies)
        session.start(now: referenceDate)
        session.beginItems(now: referenceDate)
        try answerRight(session, at: referenceDate.addingTimeInterval(3))

        let preferences = try XCTUnwrap(dependencies.preferences)
        let day = try XCTUnwrap(try dependencies.review.studyDay(for: referenceDate, preferences: preferences, createIfMissing: false))
        XCTAssertEqual(day.reviewsCompleted, 1)
        XCTAssertFalse(day.countsForStreak, "one item of a set is not showing up")
    }

    func testAWrongAnswerWaitsAndAMissedNewWordIsAgain() throws {
        let session = GuidedSetSession(dependencies: dependencies)
        session.start(now: referenceDate)
        session.beginItems(now: referenceDate)
        let question = try XCTUnwrap(session.currentQuestion)
        let card = try XCTUnwrap(session.currentCard)
        session.choose(optionIndex: (question.correctIndex + 1) % 4, now: referenceDate.addingTimeInterval(1))

        let feedback = try XCTUnwrap(session.feedback)
        XCTAssertFalse(feedback.isCorrect)
        XCTAssertFalse(feedback.autoAdvances, "wrong waits for 继续")
        XCTAssertEqual(feedback.rating, .again)
        XCTAssertEqual(card.phase, .learning, "graded the moment it was answered")
        XCTAssertFalse(session.canMarkKnown, "once answered, 我认识 is gone")
        session.choose(optionIndex: question.correctIndex)
        XCTAssertEqual(session.results.count, 1, "an answered item cannot be answered again")
    }

    func testMarkingKnownSwapsInTheNextWord() throws {
        let session = GuidedSetSession(dependencies: dependencies)
        session.start(now: referenceDate)
        session.beginItems(now: referenceDate)
        let count = session.itemCount
        let known = try XCTUnwrap(session.currentCard?.entry)
        let knownID = known.stableID

        session.markKnown(now: referenceDate)

        XCTAssertEqual(session.itemCount, count, "the next new word takes its place")
        XCTAssertEqual(session.wordsMarkedKnown, 1)
        XCTAssertNotEqual(session.currentCard?.entry?.stableID, knownID)
        XCTAssertEqual(session.currentQuestion?.kind, .contextGuess)
        XCTAssertFalse(session.items.contains { $0.entryStableID == knownID })
        XCTAssertTrue(session.results.isEmpty, "costs nothing")
        XCTAssertTrue(dependencies.placement.isKnown(known))
        XCTAssertFalse(known.isEnrolled)

        let account = try dependencies.context.activeAccount()
        let preferences = try XCTUnwrap(dependencies.preferences)
        let next = try dependencies.dailyWords.nextEntriesToIntroduce(for: account, preferences: preferences, limit: 100)
        XCTAssertFalse(next.contains { $0.stableID == knownID }, "never offered again")
    }

    func testHintsLowerTheGrade() throws {
        let context = dependencies.context
        let entry = try StudyLoopFixtures.makeWord(in: context, headword: "zebra", rank: 1)
        let card = try TestStore.makeCard(in: context, for: entry, phase: .review, due: referenceDate, intervalDays: 3)
        let session = GuidedSetSession(dependencies: dependencies)
        // Find a repetition count that makes the first item a typed question.
        for reps in 0..<80 {
            card.reps = reps
            session.start(now: referenceDate)
            session.beginItems(now: referenceDate)
            if session.currentQuestion?.kind == .typed { break }
        }
        try XCTSkipUnless(session.currentQuestion?.kind == .typed, "no typed question in eighty seeds")
        XCTAssertEqual(session.currentCard?.cardID, card.cardID)

        session.requestHint()
        XCTAssertEqual(session.hintText, "z…")
        session.requestHint()
        XCTAssertEqual(session.hintText, "z _ _ _ _")
        session.submitTyped("zebra", now: referenceDate.addingTimeInterval(2))
        XCTAssertEqual(session.feedback?.rating, .hard)
        XCTAssertEqual(session.feedback?.isCorrect, true)
        XCTAssertFalse(session.canRequestHint)
    }

    func testASpeedRoundEndsASetOnceEightWordsAreLearned() throws {
        let context = dependencies.context
        for index in 0..<10 {
            let entry = try StudyLoopFixtures.makeWord(in: context, headword: "known\(index)", rank: 200 + index, meaning: "已学\(index)")
            try TestStore.makeCard(in: context, for: entry, phase: .review, due: referenceDate.addingTimeInterval(-3_600), intervalDays: 4)
        }
        let session = GuidedSetSession(dependencies: dependencies)
        session.start(now: referenceDate)
        XCTAssertTrue(session.plan.hasSpeedRound)
        session.beginItems(now: referenceDate)
        var now = referenceDate
        var count = 0
        while session.stage == .item, count < 40 {
            now = now.addingTimeInterval(2)
            try answerRight(session, at: now)
            count += 1
        }
        XCTAssertEqual(session.stage, .speedRound)
        XCTAssertNil(session.speedRoundEndsAt, "waits for the learner to start the clock")

        session.beginSpeedRound(now: now)
        var right = 0
        for _ in 0..<5 {
            let item = try XCTUnwrap(session.speedRound?.current)
            session.answerSpeed(saysMatch: item.isMatch, now: now.addingTimeInterval(1))
            right += 1
        }
        let reviewsBefore = try context.fetchCount(FetchDescriptor<ReviewLog>())
        session.answerSpeed(saysMatch: true, now: now.addingTimeInterval(SpeedRound.duration + 1))
        XCTAssertEqual(session.stage, .summary, "an answer after the clock ends the round")
        XCTAssertEqual(session.summary?.speedScore, right)
        XCTAssertEqual(session.summary?.speedBest, right)
        XCTAssertEqual(session.summary?.isNewSpeedBest, true)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ReviewLog>()), reviewsBefore, "never touches scheduling")
        XCTAssertEqual(try dependencies.progress.speedBest(languageCode: "en"), right)
    }

    func testNothingToStudy() throws {
        let empty = try StudyLoopFixtures.makeDependencies()
        let session = GuidedSetSession(dependencies: empty)
        session.start(now: referenceDate)
        XCTAssertEqual(session.stage, .nothingToStudy)
    }

    // MARK: - Study view model

    func testGuidedStyleRunsTheRootSessionAsASet() throws {
        let model = StudyViewModel()
        model.start(dependencies: dependencies, options: .init(languageCode: "en"), now: referenceDate)
        XCTAssertEqual(model.phase, .guided)
        XCTAssertEqual(model.guided?.stage, .intro)
        XCTAssertFalse(model.restIfGoalAlreadyMet(), "the classic goal screen never covers a set")
    }

    func testDeckSessionsAndClassicStayOnTheQueue() throws {
        let preferences = try XCTUnwrap(dependencies.preferences)
        let deck = StudyViewModel()
        deck.start(dependencies: dependencies, options: .init(languageCode: "en", deckSlug: "anything"), now: referenceDate)
        XCTAssertNotEqual(deck.phase, .guided)
        XCTAssertNil(deck.guided)

        preferences.studyStyle = .classic
        let classic = StudyViewModel()
        classic.start(dependencies: dependencies, options: .init(languageCode: "en"), now: referenceDate)
        XCTAssertEqual(classic.phase, .reviewing)
        XCTAssertEqual(classic.currentQuestion?.kind, .flip, "classic style is unchanged")
    }
}
