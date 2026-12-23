import XCTest
import SwiftData
@testable import VocabLoop

/// The 1.1 schema, the streak rule for sets, proof of progress (§5) and topics.
@MainActor
final class StudyLoopProgressTests: XCTestCase {
    // MARK: - Schema and preferences

    func testSchemaRegistersTheNewEntities() throws {
        let names = PersistenceController.schema.entities.map(\.name)
        XCTAssertTrue(names.contains("LanguageProfile"), "\(names)")
        XCTAssertTrue(names.contains("ProgressSnapshot"), "\(names)")

        let context = try TestStore.makeContext()
        context.insert(LanguageProfile(userID: "u", languageCode: "en"))
        context.insert(ProgressSnapshot(userID: "u", dayKey: "2023-11-15", languageCode: "en", dayStart: referenceDate))
        try context.save()
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<LanguageProfile>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ProgressSnapshot>()), 1)
    }

    func testEveryoneStartsOnGuidedSets() throws {
        let context = try TestStore.makeContext()
        let preferences = try XCTUnwrap(try context.activeAccount().preferences)
        XCTAssertEqual(preferences.studyStyle, .guided)
        XCTAssertEqual(preferences.setSize, 12)
        XCTAssertEqual(preferences.newPerSet, 4)
        XCTAssertTrue(preferences.showsMochiOnStudyScreen)
        XCTAssertNil(preferences.studyTopic)

        preferences.studyStyleRaw = "something-else"
        XCTAssertEqual(preferences.studyStyle, .guided, "an unknown value reads as guided")
        preferences.setSize = 11
        XCTAssertEqual(preferences.effectiveSetSize, 12)
        preferences.setSize = 100
        XCTAssertEqual(preferences.effectiveSetSize, 16)
        preferences.newPerSet = -3
        XCTAssertEqual(preferences.effectiveNewPerSet, 0)
    }

    func testUITestsStayOnClassic() throws {
        let dependencies = try StudyLoopFixtures.makeDependencies()
        let preferences = try XCTUnwrap(dependencies.preferences)
        XCTAssertEqual(dependencies.studyStyle(for: preferences), dependencies.isFlipOnlyForUITesting ? .classic : .guided)
    }

    /// A payload queued by 1.0.x, still in the outbox after the update, must still decode.
    func testAnOldPreferencesPayloadStillDecodes() throws {
        let context = try TestStore.makeContext()
        let preferences = try XCTUnwrap(try context.activeAccount().preferences)
        let current = try JSONEncoder().encode(PreferencesSyncPayload(preferences: preferences))
        var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: current) as? [String: Any])
        for key in ["studyStyle", "setSize", "newPerSet", "showsMochiOnStudyScreen"] {
            XCTAssertNotNil(object.removeValue(forKey: key), key)
        }
        object.removeValue(forKey: "studyTopic")
        let old = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(PreferencesSyncPayload.self, from: old)
        XCTAssertNil(decoded.studyStyle)
    }

    // MARK: - Streak

    func testADayCountsForTheStreakByAFinishedSetOrAReviewOutsideOne() {
        let day = StudyDay(userID: "u", dayKey: "k", dayStart: referenceDate)
        XCTAssertFalse(day.countsForStreak)
        day.reviewsCompleted = 5
        XCTAssertTrue(day.countsForStreak, "a classic day, or any day before 1.1")
        day.setReviewsCompleted = 5
        XCTAssertFalse(day.countsForStreak, "five items of a set left unfinished")
        day.reviewsCompleted = 6
        XCTAssertTrue(day.countsForStreak, "plus one classic review")
        day.reviewsCompleted = 5
        day.setsCompleted = 1
        XCTAssertTrue(day.countsForStreak)
    }

    func testStreakCountsFinishedSets() throws {
        let context = try TestStore.makeContext()
        let account = try context.activeAccount()
        let preferences = try XCTUnwrap(account.preferences)
        pinToUTC(preferences)
        let calendar = StudyCalendar(preferences: preferences)
        let yesterday = try TestStore.makeStudyDay(in: context, userID: account.userID, calendar: calendar, daysAgo: 1, reviews: 12, from: referenceDate)
        yesterday.setReviewsCompleted = 12
        yesterday.setsCompleted = 1
        let before = try TestStore.makeStudyDay(in: context, userID: account.userID, calendar: calendar, daysAgo: 2, reviews: 3, from: referenceDate)
        before.setReviewsCompleted = 3
        try context.save()

        let streak = StreakService.streak(
            days: try context.fetch(FetchDescriptor<StudyDay>()), calendar: calendar, now: referenceDate
        )
        XCTAssertEqual(streak.current, 1, "the day before only started a set")
    }

    // MARK: - Progress

    func testEstimateFromTheStore() throws {
        let dependencies = try StudyLoopFixtures.makeDependencies()
        let context = dependencies.context
        let preferences = try XCTUnwrap(dependencies.preferences)
        let words = try StudyLoopFixtures.makeWords(in: context, prefix: "a", count: 10, cefr: .a1)
        try StudyLoopFixtures.makeWords(in: context, prefix: "b", count: 10, cefr: .b1, firstRank: 100)
        try TestStore.makeCard(in: context, for: words[0], phase: .review, due: referenceDate)
        try TestStore.makeCard(in: context, for: words[1], phase: .relearning, due: referenceDate)
        try TestStore.makeCard(in: context, for: words[2], phase: .learning, due: referenceDate)
        try dependencies.placement.markKnown(entry: words[3], review: dependencies.review)

        var estimate = try dependencies.progress.vocabularyEstimate(languageCode: "en", preferences: preferences)
        XCTAssertEqual(estimate.learnedCount, 2, "learning is not learned; relearning is")
        XCTAssertEqual(estimate.knownCount, 1)
        XCTAssertEqual(estimate.total, 3)
        XCTAssertEqual(estimate.currentBand?.band, .a1)
        XCTAssertEqual(estimate.currentBand?.masteredShare ?? 0, 0.3, accuracy: 1e-9)

        // Placed at B1: A1 is known wholesale and counted at its share.
        let result = PlacementResult(responses: [
            .init(band: .a2, answer: .right), .init(band: .a2, answer: .right), .init(band: .b1, answer: .dontKnow),
        ])
        try dependencies.placement.apply(result, preferences: preferences)
        estimate = try dependencies.progress.vocabularyEstimate(languageCode: "en", preferences: preferences)
        XCTAssertEqual(estimate.total, 10, "all ten A1 words")
        XCTAssertEqual(estimate.bands.first { $0.band == .a1 }?.isKnownWholesale, true)
        XCTAssertEqual(estimate.currentBand?.band, .b1)
    }

    func testReportsArriveOnDaySevenAndFourteen() throws {
        let dependencies = try StudyLoopFixtures.makeDependencies()
        let preferences = try XCTUnwrap(dependencies.preferences)
        try StudyLoopFixtures.makeWords(in: dependencies.context, prefix: "r", count: 5)
        let day1 = referenceDate
        let result = SetItemResult(cardID: "x", role: .review, kind: .multipleChoice, isCorrect: true, responseMS: 1_000, rating: .good)
        try dependencies.progress.recordSet(results: [result], preferences: preferences, now: day1)

        XCTAssertTrue(try dependencies.progress.reports(languageCode: "en", preferences: preferences, now: day1.addingTimeInterval(5 * 86_400)).isEmpty)

        let day7 = day1.addingTimeInterval(6 * 86_400)
        let entry = try XCTUnwrap(try dependencies.context.entry(stableID: "en:r0:1"))
        try TestStore.makeCard(in: dependencies.context, for: entry, phase: .review, due: day7.addingTimeInterval(86_400))
        try dependencies.progress.recordSet(results: [result, result], preferences: preferences, now: day7)
        try dependencies.progress.recordSpeedRound(score: 14, preferences: preferences, now: day7)

        let reports = try dependencies.progress.reports(languageCode: "en", preferences: preferences, now: day7)
        XCTAssertEqual(reports.map(\.day), [7])
        let report = try XCTUnwrap(reports.first)
        XCTAssertEqual(report.estimateStart, 0)
        XCTAssertEqual(report.estimateEnd, 1)
        XCTAssertEqual(report.learnedGain, 1)
        XCTAssertEqual(report.speedBestEnd, 14)
        XCTAssertEqual(report.daysWithSets, 2)
        XCTAssertEqual(report.setsCompleted, 2)
        XCTAssertEqual(report.accuracyByFormatEnd[.multipleChoice], 1)

        XCTAssertEqual(try dependencies.progress.pendingReport(languageCode: "en", preferences: preferences, now: day7)?.day, 7)
        try dependencies.progress.markReportSeen(day: 7, languageCode: "en")
        XCTAssertNil(try dependencies.progress.pendingReport(languageCode: "en", preferences: preferences, now: day7))

        let day14 = day1.addingTimeInterval(13 * 86_400)
        XCTAssertEqual(try dependencies.progress.reports(languageCode: "en", preferences: preferences, now: day14).map(\.day), [7, 14])
    }

    func testSpeedBestIsPerLanguageAndOnlyRises() throws {
        let dependencies = try StudyLoopFixtures.makeDependencies()
        let preferences = try XCTUnwrap(dependencies.preferences)
        XCTAssertEqual(try dependencies.progress.recordSpeedRound(score: 10, preferences: preferences, now: referenceDate).isNewBest, true)
        let lower = try dependencies.progress.recordSpeedRound(score: 7, preferences: preferences, now: referenceDate)
        XCTAssertEqual(lower.best, 10)
        XCTAssertFalse(lower.isNewBest)
        preferences.activeLanguage = .french
        XCTAssertEqual(try dependencies.progress.speedBest(languageCode: "fr"), 0)
    }

    func testABestFromTheOldScoringRuleIsReadAsNone() throws {
        let dependencies = try StudyLoopFixtures.makeDependencies()
        let preferences = try XCTUnwrap(dependencies.preferences)
        let account = try dependencies.context.activeAccount()
        // As a row from before the rule changed: a best, and no version marker.
        let profile = try XCTUnwrap(try dependencies.context.languageProfile(
            userID: account.userID, languageCode: "en", create: true
        ))
        profile.speedBest = 30
        profile.knownEntryStableIDs = ["en:kept:1"]
        let snapshot = try dependencies.progress.beginDay(preferences: preferences, now: referenceDate)
        snapshot.speedBest = 30
        snapshot.speedBestToday = 30
        snapshot.speedScoringVersion = 0

        XCTAssertEqual(try dependencies.progress.speedBest(languageCode: "en"), 0)
        XCTAssertEqual(snapshot.currentSpeedBest, 0)

        let outcome = try dependencies.progress.recordSpeedRound(score: 9, preferences: preferences, now: referenceDate)
        XCTAssertTrue(outcome.isNewBest)
        XCTAssertEqual(outcome.best, 9)
        XCTAssertEqual(try dependencies.progress.speedBest(languageCode: "en"), 9)
        XCTAssertEqual(snapshot.currentSpeedBest, 9)
        XCTAssertEqual(snapshot.currentSpeedBestToday, 9, "today's old figure does not outrank it")
        XCTAssertEqual(profile.knownEntryStableIDs, ["en:kept:1"], "nothing else is touched")
    }

    // MARK: - Topics

    func testTopicsComeFromTheDataWithRemainingAndTotal() throws {
        let dependencies = try StudyLoopFixtures.makeDependencies()
        let context = dependencies.context
        let preferences = try XCTUnwrap(dependencies.preferences)
        let deal = try StudyLoopFixtures.makeWord(in: context, headword: "deal", rank: 1, tags: ["business"])
        try StudyLoopFixtures.makeWord(in: context, headword: "invoice", rank: 2, tags: ["business", "finance"])
        try StudyLoopFixtures.makeWord(in: context, headword: "plain", rank: 3)
        try TestStore.makeCard(in: context, for: deal, phase: .review, due: referenceDate)

        let account = try context.activeAccount()
        let topics = try dependencies.dailyWords.topics(for: account, preferences: preferences)
        XCTAssertEqual(topics.map(\.tag), ["business", "finance"])
        let business = try XCTUnwrap(topics.first)
        XCTAssertEqual(business.totalWords, 2)
        XCTAssertEqual(business.remainingWords, 1, "deal is already enrolled")
        XCTAssertEqual(business.isAvailable, dependencies.entitlements.has(.topicStudy))

        let next = try dependencies.dailyWords.nextEntriesToIntroduce(
            for: account, preferences: preferences, limit: 10, topic: "finance"
        )
        XCTAssertEqual(next.map(\.headword), ["invoice"])
    }
}
