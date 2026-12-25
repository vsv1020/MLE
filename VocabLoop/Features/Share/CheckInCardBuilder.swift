import Foundation
import SwiftData

/// Today's ``CheckInCard``, read from the store for the active account and language.
@MainActor
enum CheckInCardBuilder {
    /// Fewer answers than this today and the poster prints no percentage.
    static let accuracyMinimumAnswers = 5

    /// `nil` when no set was finished today in the active language, or the store cannot be read.
    static func today(dependencies: AppDependencies, now: Date = Date()) -> CheckInCard? {
        guard let preferences = dependencies.preferences else { return nil }
        return try? card(
            context: dependencies.context, progress: dependencies.progress,
            preferences: preferences, now: now
        )
    }

    /// Days are study days (``StudyCalendar``), not calendar days. The streak and the seven-day
    /// strip cover the whole account; everything else is the active language's.
    static func card(
        context: ModelContext,
        progress: ProgressService,
        preferences: StudyPreferences,
        now: Date
    ) throws -> CheckInCard? {
        let userID = try context.activeAccount().userID
        let languageCode = preferences.activeLanguageCode
        let calendar = StudyCalendar(preferences: preferences)
        let dayKey = calendar.dayKey(for: now)
        guard let snapshot = try progress.snapshots(languageCode: languageCode).first(where: { $0.dayKey == dayKey }),
              snapshot.setsCompleted > 0
        else { return nil }

        let start = calendar.dayStart(for: now)
        let end = calendar.dayEnd(for: now)
        let logs = try context.fetch(
            FetchDescriptor<ReviewLog>(
                predicate: #Predicate {
                    $0.languageCode == languageCode && $0.reviewedAt >= start && $0.reviewedAt < end
                }
            )
        )
        let newWords = Set(logs.filter { $0.phaseBefore == .new }.map(\.entryStableID)).count
        // A word's first appearance says nothing about how much was remembered.
        let reviews = logs.filter { $0.phaseBefore != .new }
        let correct = reviews.filter { $0.rating.isSuccess }.count
        let accuracy: Double? = reviews.count >= accuracyMinimumAnswers
            ? Double(correct) / Double(reviews.count)
            : nil

        let days = try context.fetch(
            FetchDescriptor<StudyDay>(predicate: #Predicate { $0.userID == userID })
        )
        let activeKeys = Set(days.filter(\.countsForStreak).map(\.dayKey))
        let dayKeys = calendar.recentDayKeys(endingAt: now, count: 7)
        let estimate = try progress.vocabularyEstimate(languageCode: languageCode, preferences: preferences).total

        return CheckInCard(
            dayKey: dayKey,
            dateText: dateText(dayKey: dayKey),
            streak: StreakService.streak(days: days, calendar: calendar, now: now).current,
            setsToday: snapshot.setsCompleted,
            newWordsToday: newWords,
            reviewsToday: reviews.count,
            accuracy: accuracy,
            vocabularyEstimate: estimate,
            estimateGainToday: estimate - snapshot.estimateAtDayStart,
            studiedDays: dayKeys.map { activeKeys.contains($0) },
            weekdayLabels: dayKeys.map { RecapCopy.weekdayInitial(dayKey: $0) },
            languageName: LearningLanguage(rawValue: languageCode)?.displayName
        )
    }

    /// "12月25日 星期五", read from the key's own digits: the key already is the learner's day.
    static func dateText(dayKey: String) -> String {
        let parts = dayKey.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return dayKey }
        return "\(parts[1])月\(parts[2])日 \(RecapCopy.weekdayName(dayKey: dayKey))"
    }
}
