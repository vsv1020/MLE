import Foundation
import SwiftData

/// Chooses each day's new words.
///
/// The selection is **deterministic** in `(userID, dayKey, languageCode)`: the same
/// user on the same day always gets the same words, with no server call, offline, and
/// identically after a reinstall. That property is what makes "daily word" trustworthy
/// — a word that changes when you reopen the app reads as a bug — and it is why the
/// shuffle is seeded rather than random.
///
/// Words already enrolled or previously dismissed are excluded, so the surface never
/// re-offers something the user has already answered.
@MainActor
public final class DailyWordService {
    private let context: ModelContext
    private let entitlements: Entitlements

    /// - Parameter entitlements: Defaults to `nil` → the shared instance, rather than to
    ///   `.shared` directly: a default argument is evaluated nonisolated, and `Entitlements` is
    ///   `@MainActor`.
    public init(context: ModelContext, entitlements: Entitlements? = nil) {
        self.context = context
        self.entitlements = entitlements ?? .shared
    }

    /// Today's batch, generating and persisting it if it does not exist yet.
    ///
    /// Persisted rather than recomputed on every read because the *acceptance* record
    /// is not derivable, and because the words a user saw this morning must still be
    /// there this evening.
    @discardableResult
    public func batch(
        for account: UserAccount,
        preferences: StudyPreferences,
        now: Date = Date()
    ) throws -> DailyBatch {
        let calendar = StudyCalendar(preferences: preferences)
        let dayKey = calendar.dayKey(for: now)
        let language = preferences.activeLanguage
        let key = DailyBatch.makeKey(
            userID: account.userID, dayKey: dayKey, languageCode: language.rawValue
        )

        var descriptor = FetchDescriptor<DailyBatch>(predicate: #Predicate { $0.key == key })
        descriptor.fetchLimit = 1
        if let existing = try context.fetch(descriptor).first {
            return existing
        }

        let stableIDs = try selectEntryStableIDs(
            for: account, preferences: preferences, dayKey: dayKey
        )
        let batch = DailyBatch(
            userID: account.userID,
            dayKey: dayKey,
            languageCode: language.rawValue,
            entryStableIDs: stableIDs,
            now: now
        )
        context.insert(batch)
        try context.save()
        return batch
    }

    /// Resolve a batch's IDs to entries, in presentation order.
    public func entries(in batch: DailyBatch) throws -> [Entry] {
        try context.entries(stableIDs: batch.entryStableIDs)
    }

    // MARK: - Selection

    /// Pick this day's candidate words.
    ///
    /// Selection is a *weighted* deterministic draw, not a plain shuffle: candidates
    /// are ordered by frequency rank, then permuted with a seeded generator. The
    /// weighting matters — a uniform shuffle over a 10,000-word dictionary would serve
    /// mostly rare words, and a learner meeting "ubiquitous" before "because" will
    /// conclude the app is broken.
    func selectEntryStableIDs(
        for account: UserAccount,
        preferences: StudyPreferences,
        dayKey: String
    ) throws -> [String] {
        let languageCode = preferences.activeLanguage.rawValue
        let ranked = try rankedEligibleEntries(for: account, preferences: preferences)
        guard !ranked.isEmpty else { return [] }

        // Draw from a window at the front of the ranked list rather than the whole
        // dictionary, so the words offered stay level-appropriate while still varying
        // day to day.
        let target = max(0, preferences.newWordsPerDay)
        let window = Array(ranked.prefix(max(target * 12, 60)))
        // The beginner track's curated order is the point: take it as it comes.
        if isBeginnerTrack(preferences) { return window.prefix(target).map(\.stableID) }

        var generator = SeededGenerator(
            seed: Self.seed(userID: account.userID, dayKey: dayKey, languageCode: languageCode)
        )
        return window.shuffled(using: &generator).prefix(target).map(\.stableID)
    }

    /// The next words to start, most useful first, for a session that has run out of cards.
    ///
    /// Not the daily batch. The batch is an *offer* — a handful of words shown for the user to
    /// accept or decline. This is what the endless card queue draws from once everything due
    /// and everything already enrolled is done: the same eligibility rules (language, level
    /// range, not declined, deck active), in plain frequency order, with no daily shuffle,
    /// because a session that keeps going should keep going through the most common words.
    ///
    /// - Parameter topic: Only words carrying this tag (``Entry/tags``). The caller decides
    ///   whether the learner may study by topic (``PlusFeature/topicStudy``); this applies it.
    public func nextEntriesToIntroduce(
        for account: UserAccount,
        preferences: StudyPreferences,
        limit: Int,
        topic: String? = nil
    ) throws -> [Entry] {
        guard limit > 0 else { return [] }
        return Array(try rankedEligibleEntries(for: account, preferences: preferences, topic: topic).prefix(limit))
    }

    /// The topics the active language's words carry, with how many words each has and how many
    /// are still to learn (eligible to introduce now: unenrolled, not known, in the level range).
    /// Read from the data, so a topic exists exactly when some word is tagged with it. Sorted by
    /// words remaining, then name.
    public func topics(for account: UserAccount, preferences: StudyPreferences) throws -> [StudyTopic] {
        let languageCode = preferences.activeLanguage.rawValue
        let all = try context.fetch(
            FetchDescriptor<Entry>(predicate: #Predicate { $0.languageCode == languageCode })
        )
        var totals: [String: Int] = [:]
        for entry in all {
            for tag in Set(entry.tags) where !tag.isEmpty { totals[tag, default: 0] += 1 }
        }
        // Grammar words are tagged for completeness, not offered as something to study by.
        totals["function-words"] = nil
        guard !totals.isEmpty else { return [] }
        var remaining: [String: Int] = [:]
        for entry in try rankedEligibleEntries(for: account, preferences: preferences, topic: nil) {
            for tag in Set(entry.tags) where !tag.isEmpty { remaining[tag, default: 0] += 1 }
        }
        let isAvailable = entitlements.has(.topicStudy)
        return totals.map { tag, total in
            StudyTopic(tag: tag, totalWords: total, remainingWords: remaining[tag] ?? 0, isAvailable: isAvailable)
        }
        .sorted { $0.remainingWords == $1.remainingWords ? $0.tag < $1.tag : $0.remainingWords > $1.remainingWords }
    }

    /// Unenrolled, undeclined, level-appropriate entries in active decks, by frequency rank —
    /// only those tagged `topic` when one is given.
    private func rankedEligibleEntries(
        for account: UserAccount,
        preferences: StudyPreferences,
        topic: String? = nil
    ) throws -> [Entry] {
        let languageCode = preferences.activeLanguage.rawValue
        let floor = preferences.cefrFloor
        let ceiling = preferences.cefrCeiling

        let candidates = try context.fetch(
            FetchDescriptor<Entry>(predicate: #Predicate { $0.languageCode == languageCode })
        )

        // Excluded: already enrolled, dismissed on any earlier day, known (placement or
        // "我认识"), or offered by a deck the user has parked.
        let dismissed = try previouslyDismissed(userID: account.userID, languageCode: languageCode)
        let known = try context.languageProfile(
            userID: account.userID, languageCode: languageCode, create: false
        )?.knownWords ?? .none
        // Every pack offers new words to everyone since 1.1 — see `PlusCatalog`.
        let activeDeckSlugs = try activeDeckSlugs(languageCode: languageCode)

        let eligible = candidates.filter { entry in
            guard !entry.isEnrolled else { return false }
            guard !dismissed.contains(entry.stableID) else { return false }
            guard !known.contains(entryStableID: entry.stableID, cefr: entry.cefr) else { return false }
            if let topic, !entry.tags.contains(topic) { return false }
            if let level = entry.cefr, level < floor || level > ceiling { return false }
            // An entry in no deck at all (a user's own word) is always eligible.
            guard !entry.decks.isEmpty else { return true }
            return entry.decks.contains { activeDeckSlugs.contains($0.slug) }
        }

        // Rank first so any draw is over useful words.
        let beginner = isBeginnerTrack(preferences)
        return eligible.sorted { lhs, rhs in
            let a = Self.introductionKey(introRank: lhs.introRank, frequencyRank: lhs.frequencyRank, beginner: beginner)
            let b = Self.introductionKey(introRank: rhs.introRank, frequencyRank: rhs.frequencyRank, beginner: beginner)
            return a == b ? lhs.stableID < rhs.stableID : a < b
        }
    }

    /// The beginner track is a guided-style feature; classic study keeps plain frequency order.
    private func isBeginnerTrack(_ preferences: StudyPreferences) -> Bool {
        preferences.studyStyle == .guided
            && PlacementService(context: context).isBeginner(languageCode: preferences.activeLanguageCode)
    }

    /// The order new words come in: in the beginner track words with an ``Entry/introRank``
    /// first, by it; then, and otherwise, by frequency.
    nonisolated static func introductionKey(introRank: Int?, frequencyRank: Int?, beginner: Bool) -> (Int, Int) {
        (beginner ? (introRank ?? Int.max) : Int.max, frequencyRank ?? Int.max)
    }

    private func previouslyDismissed(userID: String, languageCode: String) throws -> Set<String> {
        let batches = try context.fetch(
            FetchDescriptor<DailyBatch>(
                predicate: #Predicate { $0.userID == userID && $0.languageCode == languageCode }
            )
        )
        return Set(batches.flatMap(\.dismissedEntryStableIDs))
    }

    private func activeDeckSlugs(languageCode: String) throws -> Set<String> {
        let decks = try context.fetch(
            FetchDescriptor<Deck>(predicate: #Predicate { $0.languageCode == languageCode })
        )
        return Set(decks.filter(\.isActiveForNewWords).map(\.slug))
    }

    /// Stable 64-bit seed from the three inputs that define a batch.
    ///
    /// FNV-1a rather than `Hasher`, because Swift's hashing is seeded per process — the
    /// same inputs would produce a different batch on every launch, which is precisely
    /// the bug this whole design exists to prevent.
    static func seed(userID: String, dayKey: String, languageCode: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in "\(userID)|\(dayKey)|\(languageCode)".utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return hash
    }

    // MARK: - Actions

    /// Enrol a daily word and record the acceptance.
    ///
    /// - Returns: The cards actually created. This is **not** always
    ///   `preferences.enabledDirections.count` — a cloze card is skipped for an entry with no
    ///   maskable example, and re-accepting a word creates nothing. Callers that display a
    ///   card count must use this rather than assuming.
    @discardableResult
    public func accept(
        entry: Entry,
        in batch: DailyBatch,
        preferences: StudyPreferences,
        reviewService: ReviewService,
        now: Date = Date()
    ) throws -> [Card] {
        let created = try reviewService.enroll(entry: entry, preferences: preferences, now: now)
        batch.markAccepted(entry.stableID, now: now)
        try context.save()
        return created
    }

    /// Decline a daily word. It will not be offered again.
    public func dismiss(entry: Entry, in batch: DailyBatch, now: Date = Date()) throws {
        batch.markDismissed(entry.stableID, now: now)
        try context.save()
    }
}

/// A topic tag of the active language, for the topic picker.
public struct StudyTopic: Identifiable, Hashable, Sendable {
    /// The tag as the content carries it (`business`, `travel`, …). Display names are the UI's.
    public var tag: String
    public var totalWords: Int
    /// Words that studying this topic would still introduce.
    public var remainingWords: Int
    /// `false` without Plus (``PlusFeature/topicStudy``): show the topic with a lock.
    public var isAvailable: Bool

    public var id: String { tag }

    public init(tag: String, totalWords: Int, remainingWords: Int, isAvailable: Bool) {
        self.tag = tag
        self.totalWords = totalWords
        self.remainingWords = remainingWords
        self.isAvailable = isAvailable
    }
}
