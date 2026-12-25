import Foundation
import SwiftData

/// What the app knows about one learner in one language beyond their cards: the placement
/// result, the words they said they already know, the speed-round best, and when their first
/// guided set happened (docs/STUDY-LOOP-1.1.md §2, §4, §5).
///
/// A new entity, for the reason ``EngagementProfile`` gives: adding an entity is always a
/// lightweight migration, and nothing here can corrupt the account or the scheduler settings.
/// Every stored property has a literal declaration default.
///
/// "Known" is stored as a marker, not as cards. Placement can make two thousand words known at
/// once; creating a card for each would flood the store, the sync outbox and every statistic.
/// Instead ``knownBelowBandRaw`` covers whole bands and ``knownEntryStableIDs`` the single words
/// marked "我认识" — a few hundred at most.
@Model
public final class LanguageProfile {
    /// `"<userID>|<languageCode>"`.
    @Attribute(.unique) public var key: String = ""
    public var userID: String = ""
    public var languageCode: String = ""

    // MARK: Placement

    /// When placement was last applied. `nil` until the learner takes it.
    public var placedAt: Date? = nil
    /// The band placement measured (``CEFRLevel`` raw value): the first band below 80 % known.
    public var measuredBandRaw: String? = nil
    /// Estimated known share per band from the last placement, `CEFRLevel.rawValue → 0…1`.
    public var bandSharesRaw: [String: Double] = [:]
    /// Every word in a band below this one counts as known: never introduced, counted in the
    /// vocabulary estimate. `nil` means no band is known wholesale.
    public var knownBelowBandRaw: String? = nil
    /// The one-time "take the placement check" card was dismissed.
    public var placementInviteDismissed: Bool = false

    // MARK: Beginner track (入门模式, docs/STUDY-LOOP-1.1.md §8)

    /// What the learner chose, or what the automatic switch-off wrote. `nil` until either; read
    /// through ``isBeginner``. Optional with a declaration default: a lightweight migration.
    public var beginnerChoice: Bool? = nil
    /// The language already had ``beginnerWordLimit`` learned words when ``beginnerChoice`` was
    /// last written, so the automatic switch-off has had its turn and does not undo a choice.
    public var beginnerPastLimit: Bool = false

    // MARK: Known words

    /// Words marked "我认识" one at a time, by ``Entry/stableID``.
    public var knownEntryStableIDs: [String] = []

    // MARK: Sets

    /// Best speed-round score in this language, under the rule ``speedScoringVersion`` names.
    /// Read it through ``currentSpeedBest``.
    public var speedBest: Int = 0
    /// ``SpeedRound/scoringVersion`` when ``speedBest`` was set.
    public var speedScoringVersion: Int = 0
    /// ``StudyCalendar`` day key of the first finished guided set — day 1 of the 7- and 14-day
    /// reports. Empty until then.
    public var firstSetDayKey: String = ""
    /// Report days (7, 14) the learner has already opened.
    public var seenReportDays: [Int] = []

    public var updatedAt: Date = Date()

    public init(userID: String, languageCode: String, now: Date = Date()) {
        self.key = LanguageProfile.makeKey(userID: userID, languageCode: languageCode)
        self.userID = userID
        self.languageCode = languageCode
        self.placedAt = nil
        self.measuredBandRaw = nil
        self.bandSharesRaw = [:]
        self.knownBelowBandRaw = nil
        self.placementInviteDismissed = false
        self.beginnerChoice = nil
        self.beginnerPastLimit = false
        self.knownEntryStableIDs = []
        self.speedBest = 0
        self.speedScoringVersion = 0
        self.firstSetDayKey = ""
        self.seenReportDays = []
        self.updatedAt = now
    }

    public static func makeKey(userID: String, languageCode: String) -> String {
        "\(userID)|\(languageCode)"
    }

    public var hasPlacement: Bool { placedAt != nil }

    /// Learned words (past the learning steps) at which the beginner track switches itself off.
    public static let beginnerWordLimit = 150

    /// Whether the beginner track applies, before the automatic switch-off
    /// (``PlacementService/isBeginner(languageCode:now:)`` applies that).
    public var isBeginner: Bool {
        LanguageProfile.isBeginner(languageCode: languageCode, choice: beginnerChoice, hasPlacement: hasPlacement)
    }

    /// The rule: never for a language without a beginner track (English); else the choice when
    /// one was made; else yes until placement has been taken.
    public static func isBeginner(languageCode: String, choice: Bool?, hasPlacement: Bool) -> Bool {
        guard LearningLanguage(code: languageCode)?.hasBeginnerTrack == true else { return false }
        return choice ?? !hasPlacement
    }

    /// The best under today's scoring rule; `0` when the stored one is from an older rule.
    public var currentSpeedBest: Int {
        speedScoringVersion == SpeedRound.scoringVersion ? speedBest : 0
    }

    public var measuredBand: CEFRLevel? {
        measuredBandRaw.flatMap(CEFRLevel.init(rawValue:))
    }

    public var knownBelowBand: CEFRLevel? {
        get { knownBelowBandRaw.flatMap(CEFRLevel.init(rawValue:)) }
        set { knownBelowBandRaw = newValue?.rawValue }
    }

    /// Placement's known share per band. Bands placement did not report read as `0`.
    public var bandShares: [CEFRLevel: Double] {
        var shares: [CEFRLevel: Double] = [:]
        for (raw, share) in bandSharesRaw {
            if let band = CEFRLevel(rawValue: raw) { shares[band] = min(max(share, 0), 1) }
        }
        return shares
    }

    /// What introduction must skip, as a value that crosses into ``ReviewQueueBuilder``.
    public var knownWords: KnownWords {
        KnownWords(below: knownBelowBand, entryStableIDs: Set(knownEntryStableIDs))
    }

    public func touch(_ now: Date = Date()) { updatedAt = now }
}

/// Words the learner already knows and must never be introduced as new.
public struct KnownWords: Hashable, Sendable {
    /// Every word in a band below this one is known.
    public var below: CEFRLevel?
    /// Single words marked known.
    public var entryStableIDs: Set<String>

    public static let none = KnownWords(below: nil, entryStableIDs: [])

    public init(below: CEFRLevel?, entryStableIDs: Set<String>) {
        self.below = below
        self.entryStableIDs = entryStableIDs
    }

    public var isEmpty: Bool { below == nil && entryStableIDs.isEmpty }

    /// `true` when the word with this ID and level is known. A word with no level (one the user
    /// added) is only ever known by being marked.
    public func contains(entryStableID: String, cefr: CEFRLevel?) -> Bool {
        if entryStableIDs.contains(entryStableID) { return true }
        if let below, let cefr, cefr < below { return true }
        return false
    }
}

/// One day's progress in one language, for the set summary's "today's change" and the 7- and
/// 14-day reports (docs/STUDY-LOOP-1.1.md §5).
///
/// Written when a guided set starts (creating the day's row with the morning's estimate) and
/// rewritten when a set or speed round finishes. Never rewritten for a past day, so the reports
/// compare what was true then with what is true now.
@Model
public final class ProgressSnapshot {
    /// `"<userID>|<dayKey>|<languageCode>"`.
    @Attribute(.unique) public var key: String = ""
    public var userID: String = ""
    public var dayKey: String = ""
    public var languageCode: String = ""
    /// Start of the study day, for sorting and range queries.
    public var dayStart: Date = Date(timeIntervalSince1970: 0)

    /// ``VocabularyEstimator`` result before the day's first set.
    public var estimateAtDayStart: Int = 0
    /// ``VocabularyEstimator`` result after the day's latest set.
    public var vocabularyEstimate: Int = 0
    /// Words past the learning steps before the day's first set.
    public var learnedAtDayStart: Int = 0
    /// Words past the learning steps, at the day's latest set.
    public var learnedCount: Int = 0
    /// Answers per ``QuestionKind`` raw value, today, across guided sets.
    public var formatAnswered: [String: Int] = [:]
    /// Correct answers per ``QuestionKind`` raw value, today, across guided sets.
    public var formatCorrect: [String: Int] = [:]
    /// The language's speed-round best at the day's latest set.
    public var speedBest: Int = 0
    /// Best speed-round score today.
    public var speedBestToday: Int = 0
    /// ``SpeedRound/scoringVersion`` the two speed figures above were recorded under.
    public var speedScoringVersion: Int = 0
    public var setsCompleted: Int = 0

    public var updatedAt: Date = Date()

    public init(userID: String, dayKey: String, languageCode: String, dayStart: Date, now: Date = Date()) {
        self.key = ProgressSnapshot.makeKey(userID: userID, dayKey: dayKey, languageCode: languageCode)
        self.userID = userID
        self.dayKey = dayKey
        self.languageCode = languageCode
        self.dayStart = dayStart
        self.estimateAtDayStart = 0
        self.vocabularyEstimate = 0
        self.learnedAtDayStart = 0
        self.learnedCount = 0
        self.formatAnswered = [:]
        self.formatCorrect = [:]
        self.speedBest = 0
        self.speedBestToday = 0
        self.speedScoringVersion = 0
        self.setsCompleted = 0
        self.updatedAt = now
    }

    public static func makeKey(userID: String, dayKey: String, languageCode: String) -> String {
        "\(userID)|\(dayKey)|\(languageCode)"
    }

    /// ``speedBest`` if recorded under today's scoring rule, else `0`.
    public var currentSpeedBest: Int {
        speedScoringVersion == SpeedRound.scoringVersion ? speedBest : 0
    }

    /// ``speedBestToday`` if recorded under today's scoring rule, else `0`.
    public var currentSpeedBestToday: Int {
        speedScoringVersion == SpeedRound.scoringVersion ? speedBestToday : 0
    }

    /// Drop speed figures from an older rule before writing new ones beside them.
    public func adoptCurrentSpeedScoring() {
        guard speedScoringVersion != SpeedRound.scoringVersion else { return }
        speedBest = 0
        speedBestToday = 0
        speedScoringVersion = SpeedRound.scoringVersion
    }

    /// Accuracy per format today, `nil` entries left out.
    public var accuracyByFormat: [QuestionKind: Double] {
        var result: [QuestionKind: Double] = [:]
        for (raw, answered) in formatAnswered where answered > 0 {
            guard let kind = QuestionKind(rawValue: raw) else { continue }
            result[kind] = Double(formatCorrect[raw] ?? 0) / Double(answered)
        }
        return result
    }

    /// Accuracy over every format today, or `nil` before any answer.
    public var accuracy: Double? {
        let answered = formatAnswered.values.reduce(0, +)
        guard answered > 0 else { return nil }
        return Double(formatCorrect.values.reduce(0, +)) / Double(answered)
    }

    public func touch(_ now: Date = Date()) { updatedAt = now }
}

public extension ModelContext {
    /// The learner's profile for a language, created on first use when `create` is `true`.
    func languageProfile(userID: String, languageCode: String, create: Bool) throws -> LanguageProfile? {
        let key = LanguageProfile.makeKey(userID: userID, languageCode: languageCode)
        var descriptor = FetchDescriptor<LanguageProfile>(predicate: #Predicate { $0.key == key })
        descriptor.fetchLimit = 1
        if let existing = try fetch(descriptor).first { return existing }
        guard create else { return nil }
        let profile = LanguageProfile(userID: userID, languageCode: languageCode)
        insert(profile)
        return profile
    }

    /// The active account's known words in a language. ``KnownWords/none`` without a profile.
    func knownWords(languageCode: String) throws -> KnownWords {
        let userID = try activeAccount().userID
        return try languageProfile(userID: userID, languageCode: languageCode, create: false)?.knownWords ?? .none
    }
}
