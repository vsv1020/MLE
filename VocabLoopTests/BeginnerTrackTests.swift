import XCTest
import SwiftData
@testable import VocabLoop

/// The beginner track (入门模式, docs/STUDY-LOOP-1.1.md §8).
@MainActor
final class BeginnerTrackTests: XCTestCase {
    private var dependencies: AppDependencies!

    override func setUpWithError() throws {
        try super.setUpWithError()
        dependencies = try StudyLoopFixtures.makeDependencies()
    }

    override func tearDown() {
        dependencies = nil
        super.tearDown()
    }

    private func study(_ language: LearningLanguage) throws -> StudyPreferences {
        let preferences = try XCTUnwrap(dependencies.preferences)
        preferences.activeLanguage = language
        return preferences
    }

    @discardableResult
    private func makeThaiWords(_ count: Int) throws -> [Entry] {
        let words = try StudyLoopFixtures.makeWords(
            in: dependencies.context, prefix: "คำ", count: count, language: .thai
        )
        for (index, word) in words.enumerated() {
            word.phonetic = "kham"
            word.grammarNotes = ["toneMarks": "kham · 中 \(index)"]
        }
        try dependencies.context.save()
        return words
    }

    private func makeLearned(_ entries: [Entry]) throws {
        for entry in entries {
            try TestStore.makeCard(
                in: dependencies.context, for: entry, phase: .review,
                due: referenceDate.addingTimeInterval(30 * 86_400)
            )
        }
    }

    // MARK: - Who is in the track

    func testTheRule() {
        XCTAssertTrue(LanguageProfile.isBeginner(languageCode: "th", choice: nil, hasPlacement: false))
        XCTAssertTrue(LanguageProfile.isBeginner(languageCode: "fr", choice: nil, hasPlacement: false))
        XCTAssertFalse(LanguageProfile.isBeginner(languageCode: "th", choice: nil, hasPlacement: true))
        XCTAssertFalse(LanguageProfile.isBeginner(languageCode: "th", choice: false, hasPlacement: false))
        XCTAssertTrue(LanguageProfile.isBeginner(languageCode: "fr", choice: true, hasPlacement: true))
        XCTAssertFalse(LanguageProfile.isBeginner(languageCode: "en", choice: true, hasPlacement: false))
    }

    func testPlacementChoices() throws {
        let placement = dependencies.placement
        XCTAssertFalse(placement.isBeginner(languageCode: "en"))
        XCTAssertTrue(placement.isBeginner(languageCode: "th"))

        let preferences = try study(.thai)
        preferences.cefrFloor = .b1
        let zero = try placement.startFromZero(preferences: preferences, now: referenceDate)
        XCTAssertEqual(zero.floor, .a1)
        XCTAssertEqual(preferences.cefrFloor, .a1)
        XCTAssertTrue(placement.isBeginner(languageCode: "th"), "placed, and chosen")

        let higher = PlacementResult(responses: [
            PlacementResponse(band: .a2, answer: .right), PlacementResponse(band: .a2, answer: .right),
            PlacementResponse(band: .b1, answer: .wrong), PlacementResponse(band: .b1, answer: .wrong),
        ])
        XCTAssertGreaterThan(higher.floor, .a1)
        try placement.apply(higher, preferences: preferences, now: referenceDate)
        XCTAssertFalse(placement.isBeginner(languageCode: "th"))

        try placement.apply(PlacementResult(responses: []), preferences: preferences, now: referenceDate)
        XCTAssertTrue(placement.isBeginner(languageCode: "th"), "a result of A1 keeps the track")
    }

    func testTheTrackSwitchesItselfOffOnceAndAChoiceAfterwardsStands() throws {
        let words = try makeThaiWords(LanguageProfile.beginnerWordLimit)
        try makeLearned(Array(words.dropLast()))
        XCTAssertTrue(dependencies.placement.isBeginner(languageCode: "th"))

        try makeLearned([try XCTUnwrap(words.last)])
        XCTAssertFalse(dependencies.placement.isBeginner(languageCode: "th"))
        XCTAssertEqual(try dependencies.placement.profile(languageCode: "th").beginnerChoice, false)

        try dependencies.placement.setBeginner(true, languageCode: "th")
        XCTAssertTrue(dependencies.placement.isBeginner(languageCode: "th"))
    }

    // MARK: - The ladder

    private func kinds(phase: LearningPhase, interval: Double, availability: FormatAvailability) -> Set<QuestionKind> {
        Set((0..<200).map { seed in
            QuestionGenerator.guidedKind(
                phase: phase, intervalDays: interval, seed: UInt64(seed), previous: nil,
                availability: availability, isBeginner: true
            )
        })
    }

    func testTheLadder() {
        let french = FormatAvailability(
            distractorCount: 3, hasSpeech: true, hasLocatableExample: true, canBuildSentence: true, canType: true
        )
        XCTAssertEqual(kinds(phase: .new, interval: 0, availability: french), [.introduce])
        XCTAssertEqual(kinds(phase: .learning, interval: 0, availability: french), [.listenChoose, .multipleChoice])
        XCTAssertEqual(kinds(phase: .relearning, interval: 0, availability: french), [.listenChoose, .multipleChoice])
        XCTAssertEqual(
            kinds(phase: .review, interval: 10, availability: french),
            [.listenChoose, .multipleChoice, .clozeChoose]
        )
        XCTAssertEqual(
            kinds(phase: .review, interval: 21, availability: french),
            [.listenChoose, .multipleChoice, .clozeChoose, .typed, .sentenceBuild]
        )

        let thai = FormatAvailability(
            distractorCount: 3, hasSpeech: true, hasLocatableExample: true, canBuildSentence: false, canType: false
        )
        XCTAssertEqual(
            kinds(phase: .review, interval: 60, availability: thai),
            [.listenChoose, .multipleChoice, .clozeChoose]
        )
    }

    func testOptionsAreMeaningsForListeningAndWordsWithRomanizationForCloze() throws {
        let words = try makeThaiWords(8)
        let card = try TestStore.makeCard(
            in: dependencies.context, for: words[0], phase: .review, due: referenceDate
        )
        let generator = dependencies.questions
        try generator.prepare(languageCode: "th", nativeCodes: ["zh"])

        let listen = generator.makeGuided(
            for: card, previous: nil, hasSpeech: true, forcing: .listenChoose, isBeginner: true
        )
        XCTAssertTrue(listen.offersMeanings)
        XCTAssertEqual(listen.options[listen.correctIndex].text, "คำ0的意思")
        XCTAssertEqual(listen.answerText, "คำ0", "what is spoken")

        let cloze = generator.makeGuided(
            for: card, previous: nil, hasSpeech: true, forcing: .clozeChoose, isBeginner: true
        )
        XCTAssertEqual(cloze.options[cloze.correctIndex].text, "คำ0")
        XCTAssertEqual(cloze.options[cloze.correctIndex].reading, "kham · 中 0")
        XCTAssertEqual(cloze.prompt, "我今天在公园看到了它。")

        let usual = generator.makeGuided(for: card, previous: nil, hasSpeech: true, forcing: .listenChoose)
        XCTAssertFalse(usual.offersMeanings)
        XCTAssertEqual(usual.options[usual.correctIndex].text, "คำ0")
    }

    // MARK: - 认识卡

    func testAThaiBeginnerIsTaughtFirstAndAskedOnTheSecondAppearance() throws {
        try makeThaiWords(20)
        _ = try study(.thai)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "BeginnerTrackTests.\(UUID().uuidString)"))
        let session = GuidedSetSession(dependencies: dependencies, defaults: defaults)
        session.start(now: referenceDate)
        session.beginItems(now: referenceDate)

        XCTAssertTrue(session.isBeginner)
        XCTAssertEqual(session.currentQuestion?.kind, .introduce)
        let card = try XCTUnwrap(session.currentCard)
        session.finishIntroduction(now: referenceDate.addingTimeInterval(3))
        XCTAssertEqual(card.phase, .learning)
        XCTAssertEqual(card.schedulingState.stepIndex, 0)
        XCTAssertEqual(card.reviews.map(\.phaseBefore), [.new])
        XCTAssertNil(session.feedback)

        var now = referenceDate.addingTimeInterval(3)
        var askedAgain: QuestionKind?
        var count = 0
        while session.stage == .item, count < 40 {
            now = now.addingTimeInterval(2)
            let question = try XCTUnwrap(session.currentQuestion)
            if session.currentCard?.cardID == card.cardID { askedAgain = question.kind }
            if question.kind == .introduce {
                session.finishIntroduction(now: now)
            } else {
                session.choose(optionIndex: question.correctIndex, now: now)
                session.advance(now: now)
            }
            count += 1
        }
        XCTAssertTrue(askedAgain == .listenChoose || askedAgain == .multipleChoice)

        let summary = try XCTUnwrap(session.summary)
        XCTAssertEqual(summary.newWords, 6)
        XCTAssertEqual(summary.answeredCount, 6, "认识卡 are not answers")
        XCTAssertEqual(summary.accuracy, 1)
        let snapshot = try XCTUnwrap(try dependencies.progress.snapshots(languageCode: "th").last)
        XCTAssertNil(snapshot.formatAnswered[QuestionKind.introduce.rawValue])
        let preferences = try XCTUnwrap(dependencies.preferences)
        let day = try XCTUnwrap(try dependencies.review.studyDay(for: now, preferences: preferences, createIfMissing: false))
        XCTAssertEqual(day.reviewsCompleted, 6)
        XCTAssertEqual(day.correctCount, 6)
        XCTAssertEqual(day.newCardsIntroduced, 6)
    }

    // MARK: - First words

    func testNewWordsComeInIntroRankOrderOnlyInTheTrack() throws {
        let words = try makeThaiWords(5)
        words[4].introRank = 1
        words[2].introRank = 2
        try dependencies.context.save()
        let preferences = try study(.thai)
        let account = try dependencies.context.activeAccount()
        func next() throws -> [String] {
            try dependencies.dailyWords.nextEntriesToIntroduce(for: account, preferences: preferences, limit: 3)
                .map(\.headword)
        }

        XCTAssertEqual(try next(), ["คำ4", "คำ2", "คำ0"])
        preferences.studyStyle = .classic
        XCTAssertEqual(try next(), ["คำ0", "คำ1", "คำ2"])
        preferences.studyStyle = .guided
        try dependencies.placement.setBeginner(false, languageCode: "th")
        XCTAssertEqual(try next(), ["คำ0", "คำ1", "คำ2"])
    }

    func testSeedEntriesDecodeIntroRank() throws {
        let json = #"{"headword": "a", "introRank": 7, "senses": []}"#
        XCTAssertEqual(try JSONDecoder().decode(SeedEntry.self, from: Data(json.utf8)).introRank, 7)
        let without = #"{"headword": "a", "senses": []}"#
        XCTAssertNil(try JSONDecoder().decode(SeedEntry.self, from: Data(without.utf8)).introRank)
    }

    // MARK: - French spelling

    func testAMissingAccentIsANearMiss() {
        XCTAssertEqual(TypedAnswerMatcher.beginnerFrenchMatch(typed: "cafe", answer: "café"), .nearMiss)
        XCTAssertEqual(TypedAnswerMatcher.beginnerFrenchMatch(typed: "Café ", answer: "café"), .exact)
        XCTAssertEqual(TypedAnswerMatcher.beginnerFrenchMatch(typed: "soeur", answer: "sœur"), .nearMiss)
        XCTAssertEqual(TypedAnswerMatcher.beginnerFrenchMatch(typed: "the", answer: "café"), .wrong)
        XCTAssertEqual(TypedAnswerMatcher.match(typed: "cafe", answer: "café"), .exact, "unchanged elsewhere")
    }
}
