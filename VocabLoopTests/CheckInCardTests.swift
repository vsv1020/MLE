import SwiftData
import XCTest
@testable import VocabLoop

/// The guided style's daily check-in poster: what it reads from the store, and its wording.
@MainActor
final class CheckInCardTests: XCTestCase {
    private func card(_ dependencies: AppDependencies, now: Date) throws -> CheckInCard? {
        let preferences = try XCTUnwrap(dependencies.preferences)
        return try CheckInCardBuilder.card(
            context: dependencies.context, progress: dependencies.progress,
            preferences: preferences, now: now
        )
    }

    /// Introduce `count` words and answer each once more; the first answer after `count`
    /// introductions is wrong.
    private func study(_ count: Int, in dependencies: AppDependencies, now: Date) throws {
        let preferences = try XCTUnwrap(dependencies.preferences)
        let entries = try StudyLoopFixtures.makeWords(in: dependencies.context, prefix: "word", count: count)
        for (index, entry) in entries.enumerated() {
            let created = try dependencies.review.enroll(entry: entry, preferences: preferences, now: now)
            let card = try XCTUnwrap(created.first)
            try dependencies.review.grade(
                card: card, rating: .good, preferences: preferences, inGuidedSet: true, now: now
            )
            try dependencies.review.grade(
                card: card, rating: index == 0 ? .again : .good, preferences: preferences,
                inGuidedSet: true, now: now
            )
        }
    }

    func testNoCardBeforeASetIsFinished() throws {
        let dependencies = try StudyLoopFixtures.makeDependencies()
        let preferences = try XCTUnwrap(dependencies.preferences)
        XCTAssertNil(try card(dependencies, now: referenceDate))

        try dependencies.progress.beginDay(preferences: preferences, now: referenceDate)
        try study(2, in: dependencies, now: referenceDate)
        XCTAssertNil(try card(dependencies, now: referenceDate))
    }

    func testCardCountsTodaysSet() throws {
        let dependencies = try StudyLoopFixtures.makeDependencies()
        let preferences = try XCTUnwrap(dependencies.preferences)
        try dependencies.progress.beginDay(preferences: preferences, now: referenceDate)
        try study(5, in: dependencies, now: referenceDate)
        try dependencies.progress.recordSet(results: [], preferences: preferences, now: referenceDate)

        let today = try XCTUnwrap(card(dependencies, now: referenceDate))
        XCTAssertEqual(today.dayKey, "2023-11-15")
        XCTAssertEqual(today.dateText, "11月15日 星期三")
        XCTAssertEqual(today.streak, 1)
        XCTAssertEqual(today.setsToday, 1)
        XCTAssertEqual(today.newWordsToday, 5)
        XCTAssertEqual(today.reviewsToday, 5)
        XCTAssertEqual(try XCTUnwrap(today.accuracy), 0.8, accuracy: 0.001)
        XCTAssertEqual(today.estimateGainToday, today.vocabularyEstimate)
        XCTAssertEqual(today.studiedDays, [false, false, false, false, false, false, true])
        XCTAssertEqual(today.weekdayLabels, ["四", "五", "六", "日", "一", "二", "三"])
        XCTAssertEqual(today.languageName, "英语")
    }

    func testFewAnswersGiveNoAccuracy() throws {
        let dependencies = try StudyLoopFixtures.makeDependencies()
        let preferences = try XCTUnwrap(dependencies.preferences)
        try study(4, in: dependencies, now: referenceDate)
        try dependencies.progress.recordSet(results: [], preferences: preferences, now: referenceDate)

        XCTAssertNil(try XCTUnwrap(card(dependencies, now: referenceDate)).accuracy)
    }

    func testCardIsForTheStudyDayAndTheActiveLanguage() throws {
        let dependencies = try StudyLoopFixtures.makeDependencies()
        let preferences = try XCTUnwrap(dependencies.preferences)
        try dependencies.progress.recordSet(results: [], preferences: preferences, now: referenceDate)

        // 02:00 the next morning is still the same study day; 10:00 is not.
        XCTAssertNotNil(try card(dependencies, now: referenceDate.addingTimeInterval(16 * 3_600)))
        XCTAssertNil(try card(dependencies, now: referenceDate.addingTimeInterval(24 * 3_600)))

        preferences.activeLanguageCode = LearningLanguage.french.rawValue
        XCTAssertNil(try card(dependencies, now: referenceDate))
    }

    func testHeadline() {
        XCTAssertEqual(ShareCopy.checkInHeadline(streak: 22, sets: 2), "每日打卡：连续 22 天")
        XCTAssertEqual(ShareCopy.checkInHeadline(streak: 2, sets: 1), "每日打卡：连续 2 天")
        XCTAssertEqual(ShareCopy.checkInHeadline(streak: 1, sets: 1), "每日打卡：今天完成 1 组")
        XCTAssertEqual(ShareCopy.checkInHeadline(streak: 0, sets: 3), "每日打卡：今天完成 3 组")
    }

    func testHeadlineAndFileNameOfTheCard() {
        let card = ShareCard.checkIn(ShareCardFixtures.checkIn)
        XCTAssertEqual(card.kind, .checkIn)
        XCTAssertEqual(card.kind.rawValue, "checkin")
        XCTAssertEqual(card.headline, "每日打卡：连续 22 天")
        XCTAssertEqual(card.fileName, "麻薯背单词-checkin-2026-12-25.png")
    }
}
