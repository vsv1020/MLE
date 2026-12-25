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

    /// Device-local flags (the speed round's) start empty in every session.
    private func emptyDefaults() throws -> UserDefaults {
        try XCTUnwrap(UserDefaults(suiteName: "GuidedSetSessionTests.\(UUID().uuidString)"))
    }

    private func makeSession(defaults: UserDefaults? = nil) -> GuidedSetSession {
        let store = defaults ?? (try? emptyDefaults()) ?? .standard
        return GuidedSetSession(dependencies: dependencies, defaults: store)
    }

    /// A set whose only due card is "zebra", rebuilt until its first item is asked as `kind`.
    /// `nil` when eighty repetition counts never produce one.
    private func makeSet(asking kind: QuestionKind, intervalDays: Double) throws -> GuidedSetSession? {
        let context = dependencies.context
        let entry = try StudyLoopFixtures.makeWord(in: context, headword: "zebra", rank: 1)
        let card = try TestStore.makeCard(
            in: context, for: entry, phase: .review, due: referenceDate, intervalDays: intervalDays
        )
        let session = makeSession()
        for reps in 0..<80 {
            card.reps = reps
            session.start(now: referenceDate)
            session.beginItems(now: referenceDate)
            if session.currentQuestion?.kind == kind, session.currentCard?.cardID == card.cardID {
                return session
            }
        }
        return nil
    }

    /// Ten words past the learning steps and due: enough for a speed round.
    private func makeLearnedWords() throws {
        let context = dependencies.context
        for index in 0..<10 {
            let entry = try StudyLoopFixtures.makeWord(in: context, headword: "known\(index)", rank: 200 + index, meaning: "已学\(index)")
            try TestStore.makeCard(in: context, for: entry, phase: .review, due: referenceDate.addingTimeInterval(-3_600), intervalDays: 4)
        }
    }

    /// Answer every item correctly, two seconds apart, and return the time of the last answer.
    @discardableResult
    private func finishItems(of session: GuidedSetSession, from start: Date = Date(timeIntervalSince1970: 1_700_042_400)) throws -> Date {
        var now = start
        var count = 0
        while session.stage == .item, count < 40 {
            now = now.addingTimeInterval(2)
            try answerRight(session, at: now)
            count += 1
        }
        return now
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
            for tile in question.tiles.sorted(by: { $0.id < $1.id }) { session.placeTile(id: tile.id) }
            session.submitTiles(now: now)
        case .flip:
            session.selfGrade(remembered: true, now: now)
        case .introduce:
            XCTFail("English has no beginner track")
        }
        XCTAssertEqual(session.feedback?.isCorrect, true, "\(question.kind)")
        session.advance(now: now)
    }

    func testAFreshInstallGetsASetOfNewWordsAskedInContext() throws {
        let session = makeSession()
        session.start(now: referenceDate)

        XCTAssertEqual(session.stage, .intro)
        XCTAssertEqual(session.itemCount, 12, "nothing due: six new words, twice each")
        XCTAssertEqual(session.introLine, "这一组 12 题 · 约 2 分钟")
        XCTAssertTrue(session.introRequiresTap, "a set nobody asked for waits for a tap")

        session.beginItems(now: referenceDate)
        XCTAssertEqual(session.stage, .item)
        XCTAssertEqual(session.currentQuestion?.kind, .contextGuess)
        XCTAssertTrue(session.canMarkKnown)
        XCTAssertTrue(session.isNewWord)
    }

    func testFinishingASetCountsTheDayAndRecordsProgress() throws {
        let session = makeSession()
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
        XCTAssertEqual(summary.newWords, 6)
        XCTAssertEqual(summary.itemCount, 12)
        XCTAssertEqual(summary.answeredCount, 6, "first appearances are left out of accuracy")
        XCTAssertEqual(summary.accuracy, 1)
        XCTAssertTrue(summary.isFirstSetToday)
        XCTAssertNil(summary.speedScore)
        XCTAssertEqual(summary.vocabularyEstimate, 6, "two right answers in a row graduate a new word")
        XCTAssertEqual(summary.vocabularyChangeToday, 6)
        XCTAssertEqual(summary.wordsInLearning, 0)
        XCTAssertEqual(GuidedCopy.summaryLine(summary), "新学 6 个词 · 正确率 100% · 用时 24 秒")

        let preferences = try XCTUnwrap(dependencies.preferences)
        let day = try XCTUnwrap(try dependencies.review.studyDay(for: now, preferences: preferences, createIfMissing: false))
        XCTAssertEqual(day.setsCompleted, 1)
        XCTAssertEqual(day.setReviewsCompleted, 12)
        XCTAssertTrue(day.countsForStreak)
        XCTAssertTrue(day.goalMet, "in guided style the goal is one set")
        XCTAssertEqual(try dependencies.engagement.streak(preferences: preferences, now: now).current, 1)

        let snapshot = try XCTUnwrap(try dependencies.progress.snapshots(languageCode: "en").last)
        XCTAssertEqual(snapshot.setsCompleted, 1)
        XCTAssertEqual(snapshot.formatAnswered[QuestionKind.contextGuess.rawValue], 6)
        XCTAssertEqual(try dependencies.placement.profile(languageCode: "en").firstSetDayKey, snapshot.dayKey)

        // "再来一组" goes straight in.
        let number = session.setNumber
        session.startNextSet(now: now)
        XCTAssertFalse(session.introRequiresTap)
        XCTAssertEqual(session.setNumber, number + 1)

        // A set built by coming back to the screen waits, finished set today or not.
        session.start(now: now)
        XCTAssertTrue(session.introRequiresTap)
    }

    func testAMissedFirstAppearanceLeavesAccuracyAloneAndIsStillInLearning() throws {
        let session = makeSession()
        session.start(now: referenceDate)
        session.beginItems(now: referenceDate)
        let question = try XCTUnwrap(session.currentQuestion)
        session.choose(optionIndex: (question.correctIndex + 1) % 4, now: referenceDate.addingTimeInterval(1))
        session.advance(now: referenceDate.addingTimeInterval(1))
        try finishItems(of: session, from: referenceDate.addingTimeInterval(1))

        let summary = try XCTUnwrap(session.summary)
        XCTAssertEqual(summary.answeredCount, 6)
        XCTAssertEqual(summary.accuracy, 1)
        XCTAssertEqual(summary.wordsInLearning, 1)
    }

    func testTheSummaryAndTheIntroBelongToAStudyDayNotACalendarDay() throws {
        let preferences = try XCTUnwrap(dependencies.preferences)
        let calendar = StudyCalendar(preferences: preferences)
        let afterMidnight = referenceDate.addingTimeInterval(15 * 3_600)
        let nextStudyDay = calendar.dayEnd(for: referenceDate).addingTimeInterval(60)

        let session = makeSession()
        session.start(now: referenceDate)
        XCTAssertFalse(session.isFromEarlierStudyDay(now: afterMidnight))
        XCTAssertTrue(session.isFromEarlierStudyDay(now: nextStudyDay), "an intro left overnight")

        session.beginItems(now: referenceDate)
        XCTAssertFalse(session.isFromEarlierStudyDay(now: nextStudyDay), "a set under way is kept")
        try finishItems(of: session)
        XCTAssertEqual(session.stage, .summary)
        XCTAssertTrue(session.shouldResume(now: afterMidnight), "1am is still the same study day")
        XCTAssertFalse(session.shouldResume(now: nextStudyDay))
        XCTAssertTrue(session.isFromEarlierStudyDay(now: nextStudyDay))
    }

    func testTheLastTileDoesNotSubmitTheSentence() throws {
        let built = try makeSet(asking: .sentenceBuild, intervalDays: 30)
        let session = try XCTUnwrap(built, "no sentence question in eighty seeds")
        let question = try XCTUnwrap(session.currentQuestion)
        let ordered = question.tiles.sorted { $0.id < $1.id }
        for tile in ordered { session.placeTile(id: tile.id) }
        XCTAssertNil(session.feedback, "waits for 确定")
        XCTAssertTrue(session.canSubmitTiles)

        let last = try XCTUnwrap(ordered.last)
        session.removeTile(id: last.id)
        XCTAssertFalse(session.canSubmitTiles)
        session.submitTiles(now: referenceDate.addingTimeInterval(5))
        XCTAssertNil(session.feedback, "an unfinished sentence cannot be submitted")

        session.placeTile(id: last.id)
        session.submitTiles(now: referenceDate.addingTimeInterval(5))
        XCTAssertEqual(session.feedback?.isCorrect, true)
        XCTAssertFalse(session.canSubmitTiles)
    }

    func testANearMissWaitsToBeRead() throws {
        let built = try makeSet(asking: .typed, intervalDays: 3)
        let session = try XCTUnwrap(built, "no typed question in eighty seeds")
        session.submitTyped("zebrq", now: referenceDate.addingTimeInterval(2))
        let feedback = try XCTUnwrap(session.feedback)
        XCTAssertTrue(feedback.isCorrect)
        XCTAssertTrue(feedback.wasNearMiss)
        XCTAssertFalse(feedback.autoAdvances)
    }

    func testNotBeingAbleToListenTurnsTheItemIntoAChoiceAtNoCost() throws {
        let built = try makeSet(asking: .listenChoose, intervalDays: 3)
        // Needs an English voice on the machine running the tests.
        try XCTSkipUnless(built != nil, "no listening question available")
        let session = try XCTUnwrap(built)
        let card = try XCTUnwrap(session.currentCard)

        let later = referenceDate.addingTimeInterval(60)
        session.optOutOfListening(now: later)
        XCTAssertTrue(session.isListeningOff)
        XCTAssertEqual(session.currentQuestion?.kind, .multipleChoice)
        XCTAssertEqual(session.currentCard?.cardID, card.cardID)
        XCTAssertNil(session.feedback)
        XCTAssertTrue(session.results.isEmpty, "not counted as an answer")

        let question = try XCTUnwrap(session.currentQuestion)
        session.choose(optionIndex: question.correctIndex, now: later.addingTimeInterval(2))
        XCTAssertEqual(session.feedback?.rating, .good, "the clock restarted")
        session.advance(now: later.addingTimeInterval(2))
        var count = 0
        while session.stage == .item, count < 40 {
            XCTAssertNotEqual(session.currentQuestion?.kind, .listenChoose)
            try answerRight(session, at: later.addingTimeInterval(4))
            count += 1
        }
    }

    func testAnAbandonedSetDoesNotKeepTheStreak() throws {
        let session = makeSession()
        session.start(now: referenceDate)
        session.beginItems(now: referenceDate)
        try answerRight(session, at: referenceDate.addingTimeInterval(3))

        let preferences = try XCTUnwrap(dependencies.preferences)
        let day = try XCTUnwrap(try dependencies.review.studyDay(for: referenceDate, preferences: preferences, createIfMissing: false))
        XCTAssertEqual(day.reviewsCompleted, 1)
        XCTAssertFalse(day.countsForStreak, "one item of a set is not showing up")
    }

    func testAWrongAnswerWaitsAndAMissedNewWordIsAgain() throws {
        let session = makeSession()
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
        let session = makeSession()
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
        let built = try makeSet(asking: .typed, intervalDays: 3)
        try XCTSkipUnless(built != nil, "no typed question in eighty seeds")
        let session = try XCTUnwrap(built)

        session.requestHint()
        XCTAssertEqual(session.hintText, "z…")
        session.requestHint()
        XCTAssertEqual(session.hintText, "z _ _ _ _")
        XCTAssertFalse(session.canRequestHint, "two hints are the most")
        session.submitTyped("zebra", now: referenceDate.addingTimeInterval(2))
        XCTAssertEqual(session.feedback?.rating, .hard)
        XCTAssertEqual(session.feedback?.isCorrect, true)
        XCTAssertFalse(session.canRequestHint)
    }

    func testASpeedRoundEndsASetOnceEightWordsAreLearned() throws {
        let context = dependencies.context
        try makeLearnedWords()
        let session = makeSession()
        session.start(now: referenceDate)
        XCTAssertTrue(session.plan.hasSpeedRound)
        session.beginItems(now: referenceDate)
        let now = try finishItems(of: session)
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

    func testALaterSpeedRoundStartsByItselfAndCanStillBeSkipped() throws {
        try makeLearnedWords()
        let defaults = try emptyDefaults()
        defaults.set(true, forKey: GuidedSetSession.speedRoundStartedKey)
        let session = makeSession(defaults: defaults)
        session.start(now: referenceDate)
        session.beginItems(now: referenceDate)
        let now = try finishItems(of: session)

        XCTAssertEqual(session.stage, .speedRound)
        XCTAssertEqual(session.speedRoundEndsAt, now.addingTimeInterval(SpeedRound.duration))
        XCTAssertTrue(session.speedRoundStartedItself)

        session.skipSpeedRound(now: now.addingTimeInterval(1))
        XCTAssertEqual(session.stage, .summary)
        XCTAssertNil(session.summary?.speedScore, "a skipped round records nothing")
        XCTAssertEqual(try dependencies.progress.speedBest(languageCode: "en"), 0)
    }

    func testStartingARoundIsRememberedAndARunningOneCannotBeSkipped() throws {
        try makeLearnedWords()
        let defaults = try emptyDefaults()
        let session = makeSession(defaults: defaults)
        session.start(now: referenceDate)
        session.beginItems(now: referenceDate)
        let now = try finishItems(of: session)
        XCTAssertFalse(session.speedRoundStartedItself)

        session.beginSpeedRound(now: now)
        XCTAssertTrue(defaults.bool(forKey: GuidedSetSession.speedRoundStartedKey))
        session.skipSpeedRound(now: now)
        XCTAssertEqual(session.stage, .speedRound, "跳过 belongs to the ready screen here")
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
