import Foundation
import SwiftData

/// One band's bar on the 进度 tab and in the set summary: "B1 已掌握 37%".
public struct BandProgress: Identifiable, Hashable, Sendable {
    public var band: CEFRLevel
    public var count: BandCount
    /// What placement measured for the band, `0` without a placement.
    public var placementShare: Double
    /// Learned or marked known, or `1` for a band below the known marker.
    public var masteredShare: Double
    /// Between the floor and the ceiling: new words come from here.
    public var isStudied: Bool
    /// Below the known marker.
    public var isKnownWholesale: Bool

    public var id: CEFRLevel { band }
}

/// The vocabulary estimate with what it was built from.
public struct VocabularyEstimate: Hashable, Sendable {
    /// 词汇量估计.
    public var total: Int
    /// Words past the learning steps.
    public var learnedCount: Int
    /// Words marked "我认识" (not also learned).
    public var knownCount: Int
    /// A1…C1, in order. C2 is left out: no pack has words there.
    public var bands: [BandProgress]

    /// The band shown in the summary: the first studied band not yet 80 % mastered, else the
    /// highest studied one. `nil` when no band is studied.
    public var currentBand: BandProgress? {
        let studied = bands.filter(\.isStudied)
        return studied.first { $0.masteredShare < PlacementEngine.knownShareThreshold } ?? studied.last
    }
}

/// Day 1 against day 7 or day 14 (docs/STUDY-LOOP-1.1.md §5).
public struct ProgressReport: Identifiable, Hashable, Sendable {
    /// `7` or `14`.
    public var day: Int
    public var languageCode: String
    public var startDayKey: String
    public var endDayKey: String
    /// Before day 1's first set.
    public var estimateStart: Int
    public var estimateEnd: Int
    public var learnedStart: Int
    public var learnedEnd: Int
    /// Day 1's accuracy, and the latest day's in the window.
    public var accuracyStart: Double?
    public var accuracyEnd: Double?
    public var accuracyByFormatStart: [QuestionKind: Double]
    public var accuracyByFormatEnd: [QuestionKind: Double]
    public var speedBestStart: Int
    public var speedBestEnd: Int
    /// Days in the window with at least one finished set.
    public var daysWithSets: Int
    public var setsCompleted: Int
    public var isSeen: Bool

    public var id: Int { day }
    public var estimateGain: Int { estimateEnd - estimateStart }
    public var learnedGain: Int { learnedEnd - learnedStart }
}

/// One answered item, as the set summary and the daily snapshot count it.
public struct SetItemResult: Hashable, Sendable {
    public var cardID: String
    public var role: SetItemRole
    public var kind: QuestionKind
    public var isCorrect: Bool
    public var responseMS: Int
    /// `nil` for a retest or a word marked known: nothing was sent to the scheduler.
    public var rating: Rating?

    public init(cardID: String, role: SetItemRole, kind: QuestionKind, isCorrect: Bool, responseMS: Int, rating: Rating?) {
        self.cardID = cardID
        self.role = role
        self.kind = kind
        self.isCorrect = isCorrect
        self.responseMS = responseMS
        self.rating = rating
    }
}

/// What a finished set recorded.
public struct SetRecord: Hashable, Sendable {
    /// The first set finished today — the day's goal in guided style.
    public var isFirstSetToday: Bool
    public var snapshot: ProgressSnapshotValue
}

/// A ``ProgressSnapshot``'s numbers, as a value.
public struct ProgressSnapshotValue: Hashable, Sendable {
    public var dayKey: String
    public var estimateAtDayStart: Int
    public var vocabularyEstimate: Int
    public var learnedCount: Int
    public var accuracy: Double?
    public var speedBest: Int
    public var setsCompleted: Int

    public init(_ snapshot: ProgressSnapshot) {
        self.dayKey = snapshot.dayKey
        self.estimateAtDayStart = snapshot.estimateAtDayStart
        self.vocabularyEstimate = snapshot.vocabularyEstimate
        self.learnedCount = snapshot.learnedCount
        self.accuracy = snapshot.accuracy
        self.speedBest = snapshot.speedBest
        self.setsCompleted = snapshot.setsCompleted
    }

    /// Today's change in the estimate.
    public var estimateChangeToday: Int { vocabularyEstimate - estimateAtDayStart }
}

/// Proof of progress: the vocabulary estimate, the daily snapshot and the 7- and 14-day reports.
@MainActor
public final class ProgressService {
    private let context: ModelContext

    /// Report days, counted from the first finished guided set as day 1.
    public static let reportDays = [7, 14]

    public init(context: ModelContext) {
        self.context = context
    }

    // MARK: - Vocabulary estimate

    /// The vocabulary estimate for `languageCode`, from the store as it is now.
    ///
    /// Bands studied are the preferences' floor…ceiling for the active language, and the stored
    /// placement's range (or A1–B2) for any other.
    public func vocabularyEstimate(languageCode: String, preferences: StudyPreferences) throws -> VocabularyEstimate {
        let userID = try context.activeAccount().userID
        let profile = try context.languageProfile(userID: userID, languageCode: languageCode, create: false)
        let known = Set(profile?.knownEntryStableIDs ?? [])

        let entries = try context.fetch(
            FetchDescriptor<Entry>(predicate: #Predicate { $0.languageCode == languageCode })
        )
        let learned = try learnedEntryIDs(languageCode: languageCode)

        var counts: [CEFRLevel: BandCount] = [:]
        var unbanded = 0
        var knownCount = 0
        for entry in entries {
            let isLearned = learned.contains(entry.stableID)
            let isKnown = !isLearned && known.contains(entry.stableID)
            if isKnown { knownCount += 1 }
            guard let band = entry.cefr, PlacementEngine.bands.contains(band) else {
                if isLearned || isKnown { unbanded += 1 }
                continue
            }
            var count = counts[band] ?? BandCount(size: 0, learned: 0, known: 0)
            count.size += 1
            if isLearned { count.learned += 1 }
            if isKnown { count.known += 1 }
            counts[band] = count
        }

        let studied = studiedBands(languageCode: languageCode, profile: profile, preferences: preferences)
        let shares = profile?.bandShares ?? [:]
        let total = VocabularyEstimator.estimate(bands: counts, unbanded: unbanded, shares: shares, studied: studied)
        let knownBelow = profile?.knownBelowBand
        let bands = PlacementEngine.bands.map { band -> BandProgress in
            let count = counts[band] ?? BandCount(size: 0, learned: 0, known: 0)
            let wholesale = knownBelow.map { band < $0 } ?? false
            return BandProgress(
                band: band,
                count: count,
                placementShare: shares[band] ?? 0,
                masteredShare: VocabularyEstimator.bandShare(count, isKnownWholesale: wholesale),
                isStudied: studied.contains(band),
                isKnownWholesale: wholesale
            )
        }
        return VocabularyEstimate(total: total, learnedCount: learned.count, knownCount: knownCount, bands: bands)
    }

    /// Words with a card past the learning steps — in review, or relearning after a lapse.
    /// From card IDs, so no entry relationship is faulted in.
    func learnedEntryIDs(languageCode: String) throws -> Set<String> {
        let reviewPhase = LearningPhase.review.rawValue
        let relearningPhase = LearningPhase.relearning.rawValue
        let cards = try context.fetch(
            FetchDescriptor<Card>(predicate: #Predicate {
                $0.languageCode == languageCode && ($0.phaseRaw == reviewPhase || $0.phaseRaw == relearningPhase)
            })
        )
        var ids = Set<String>()
        for card in cards {
            if let hash = card.cardID.lastIndex(of: "#") { ids.insert(String(card.cardID[..<hash])) }
        }
        return ids
    }

    private func studiedBands(languageCode: String, profile: LanguageProfile?, preferences: StudyPreferences) -> Set<CEFRLevel> {
        let floor: CEFRLevel
        let ceiling: CEFRLevel
        if languageCode == preferences.activeLanguageCode {
            floor = preferences.cefrFloor
            ceiling = preferences.cefrCeiling
        } else if let measured = profile?.measuredBand {
            let bands = PlacementEngine.bands
            let index = bands.firstIndex(of: measured) ?? 0
            floor = measured
            ceiling = bands[min(index + 1, bands.count - 1)]
        } else {
            floor = .a1
            ceiling = .b2
        }
        return Set(PlacementEngine.bands.filter { $0 >= floor && $0 <= ceiling })
    }

    // MARK: - Daily snapshot

    /// Today's snapshot for the active language, created — with the estimate as it stands before
    /// today's first set — if this is the first time today. Call when a set starts.
    @discardableResult
    public func beginDay(preferences: StudyPreferences, now: Date = Date()) throws -> ProgressSnapshot {
        let calendar = StudyCalendar(preferences: preferences)
        let userID = try context.activeAccount().userID
        let languageCode = preferences.activeLanguageCode
        let dayKey = calendar.dayKey(for: now)
        if let existing = try snapshot(userID: userID, dayKey: dayKey, languageCode: languageCode) {
            existing.adoptCurrentSpeedScoring()
            return existing
        }
        let estimate = try vocabularyEstimate(languageCode: languageCode, preferences: preferences)
        let profile = try context.languageProfile(userID: userID, languageCode: languageCode, create: false)
        let snapshot = ProgressSnapshot(
            userID: userID, dayKey: dayKey, languageCode: languageCode,
            dayStart: calendar.dayStart(for: now), now: now
        )
        snapshot.estimateAtDayStart = estimate.total
        snapshot.vocabularyEstimate = estimate.total
        snapshot.learnedAtDayStart = estimate.learnedCount
        snapshot.learnedCount = estimate.learnedCount
        snapshot.speedBest = profile?.currentSpeedBest ?? 0
        snapshot.speedScoringVersion = SpeedRound.scoringVersion
        context.insert(snapshot)
        try context.save()
        return snapshot
    }

    /// Record a finished set: the day's snapshot, the day's streak row (``StudyDay/setsCompleted``,
    /// and the goal latch — in guided style the goal is one set), and day 1 for the reports.
    @discardableResult
    public func recordSet(results: [SetItemResult], preferences: StudyPreferences, now: Date = Date()) throws -> SetRecord {
        let calendar = StudyCalendar(preferences: preferences)
        let account = try context.activeAccount()
        let userID = account.userID
        let languageCode = preferences.activeLanguageCode
        let dayKey = calendar.dayKey(for: now)

        let snapshot = try beginDay(preferences: preferences, now: now)
        let estimate = try vocabularyEstimate(languageCode: languageCode, preferences: preferences)
        snapshot.vocabularyEstimate = estimate.total
        snapshot.learnedCount = estimate.learnedCount
        var answered = snapshot.formatAnswered
        var correct = snapshot.formatCorrect
        // A 认识卡 asks nothing, so it is no part of any format's tally.
        for result in results where result.kind != .introduce {
            answered[result.kind.rawValue, default: 0] += 1
            if result.isCorrect { correct[result.kind.rawValue, default: 0] += 1 }
        }
        snapshot.formatAnswered = answered
        snapshot.formatCorrect = correct
        snapshot.setsCompleted += 1
        snapshot.touch(now)

        let day = try studyDay(userID: userID, calendar: calendar, now: now)
        let isFirstSetToday = day.setsCompleted == 0
        day.setsCompleted += 1
        day.goalMet = true

        let profile = try context.languageProfile(userID: userID, languageCode: languageCode, create: true)
        if let profile, profile.firstSetDayKey.isEmpty {
            profile.firstSetDayKey = dayKey
            profile.touch(now)
        }
        snapshot.speedBest = profile?.currentSpeedBest ?? snapshot.speedBest
        try context.save()
        return SetRecord(isFirstSetToday: isFirstSetToday, snapshot: ProgressSnapshotValue(snapshot))
    }

    /// Record a speed-round score. Returns the language's best (including this score) and
    /// whether this score set it.
    @discardableResult
    public func recordSpeedRound(score: Int, preferences: StudyPreferences, now: Date = Date()) throws -> (best: Int, isNewBest: Bool) {
        let userID = try context.activeAccount().userID
        let languageCode = preferences.activeLanguageCode
        let profile = try context.languageProfile(userID: userID, languageCode: languageCode, create: true)
        let previous = profile?.currentSpeedBest ?? 0
        let isNewBest = score > previous
        if isNewBest {
            profile?.speedBest = score
            profile?.speedScoringVersion = SpeedRound.scoringVersion
            profile?.touch(now)
        }
        let best = max(previous, score)
        let snapshot = try beginDay(preferences: preferences, now: now)
        snapshot.speedBest = best
        snapshot.speedBestToday = max(snapshot.speedBestToday, score)
        snapshot.touch(now)
        try context.save()
        return (best, isNewBest)
    }

    /// The language's speed-round best, `0` before the first round.
    public func speedBest(languageCode: String) throws -> Int {
        let userID = try context.activeAccount().userID
        return try context.languageProfile(userID: userID, languageCode: languageCode, create: false)?.currentSpeedBest ?? 0
    }

    /// Snapshots for a language, oldest first.
    public func snapshots(languageCode: String) throws -> [ProgressSnapshot] {
        let userID = try context.activeAccount().userID
        return try context.fetch(
            FetchDescriptor<ProgressSnapshot>(
                predicate: #Predicate { $0.userID == userID && $0.languageCode == languageCode },
                sortBy: [SortDescriptor(\.dayStart)]
            )
        )
    }

    // MARK: - Reports

    /// Every report that is due by `now`: day 7 once six study days have passed since the first
    /// finished set, day 14 once thirteen have. Oldest first; reachable again from 进度.
    public func reports(languageCode: String, preferences: StudyPreferences, now: Date = Date()) throws -> [ProgressReport] {
        let userID = try context.activeAccount().userID
        guard let profile = try context.languageProfile(userID: userID, languageCode: languageCode, create: false),
              !profile.firstSetDayKey.isEmpty
        else { return [] }
        let all = try snapshots(languageCode: languageCode)
        guard let first = all.first(where: { $0.dayKey == profile.firstSetDayKey }) else { return [] }
        let calendar = StudyCalendar(preferences: preferences)
        let elapsed = calendar.dayDifference(from: first.dayStart, to: now)
        return Self.reportDays.compactMap { day -> ProgressReport? in
            guard elapsed >= day - 1 else { return nil }
            let window = all.filter {
                let offset = calendar.dayDifference(from: first.dayStart, to: $0.dayStart)
                return offset >= 0 && offset <= day - 1
            }
            guard let last = window.last else { return nil }
            return ProgressReport(
                day: day,
                languageCode: languageCode,
                startDayKey: first.dayKey,
                endDayKey: last.dayKey,
                estimateStart: first.estimateAtDayStart,
                estimateEnd: last.vocabularyEstimate,
                learnedStart: first.learnedAtDayStart,
                learnedEnd: last.learnedCount,
                accuracyStart: first.accuracy,
                accuracyEnd: last.accuracy,
                accuracyByFormatStart: first.accuracyByFormat,
                accuracyByFormatEnd: last.accuracyByFormat,
                speedBestStart: first.currentSpeedBestToday,
                speedBestEnd: last.currentSpeedBest,
                daysWithSets: window.filter { $0.setsCompleted > 0 }.count,
                setsCompleted: window.reduce(0) { $0 + $1.setsCompleted },
                isSeen: profile.seenReportDays.contains(day)
            )
        }
    }

    /// The report to offer now: the latest one not yet opened.
    public func pendingReport(languageCode: String, preferences: StudyPreferences, now: Date = Date()) throws -> ProgressReport? {
        try reports(languageCode: languageCode, preferences: preferences, now: now).last { !$0.isSeen }
    }

    public func markReportSeen(day: Int, languageCode: String, now: Date = Date()) throws {
        let userID = try context.activeAccount().userID
        guard let profile = try context.languageProfile(userID: userID, languageCode: languageCode, create: true),
              !profile.seenReportDays.contains(day) else { return }
        profile.seenReportDays.append(day)
        profile.touch(now)
        try context.save()
    }

    // MARK: - Helpers

    private func snapshot(userID: String, dayKey: String, languageCode: String) throws -> ProgressSnapshot? {
        let key = ProgressSnapshot.makeKey(userID: userID, dayKey: dayKey, languageCode: languageCode)
        var descriptor = FetchDescriptor<ProgressSnapshot>(predicate: #Predicate { $0.key == key })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    /// Today's ``StudyDay``, created when missing — the same row ``ReviewService`` writes.
    private func studyDay(userID: String, calendar: StudyCalendar, now: Date) throws -> StudyDay {
        let dayKey = calendar.dayKey(for: now)
        let key = StudyDay.makeKey(userID: userID, dayKey: dayKey)
        var descriptor = FetchDescriptor<StudyDay>(predicate: #Predicate { $0.key == key })
        descriptor.fetchLimit = 1
        if let existing = try context.fetch(descriptor).first { return existing }
        let day = StudyDay(userID: userID, dayKey: dayKey, dayStart: calendar.dayStart(for: now))
        context.insert(day)
        return day
    }
}
